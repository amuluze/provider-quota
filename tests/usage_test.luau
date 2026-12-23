--!strict
-- Regression tests for provider-quota's pure logic (usage.luau).
--
-- Run: luau tests/usage_test.luau
--
-- The Command Code case matters: omp reports its windows with used/limit and
-- no remainingFraction, so a naive read of amount.remainingFraction leaves
-- every row without a meter.

local usage = require("../usage")

local passed = 0
local failed = 0

local function check(name: string, ok: boolean, detail: string?)
	if ok then
		passed += 1
		print("ok   " .. name)
	else
		failed += 1
		print("FAIL " .. name .. (if detail ~= nil then " — " .. detail else ""))
	end
end

local function eq(name: string, got: any, want: any)
	check(name, got == want, "got " .. tostring(got) .. ", want " .. tostring(want))
end

-- A Command Code report as omp emits it: used/limit, no remainingFraction.
local COMMAND_CODE = {
	generatedAt = 1000,
	reports = {
		{
			provider = "commandcode",
			fetchedAt = 900,
			limits = {
				{
					id = "commandcode:5h",
					label = "5-hour limit",
					window = { id = "5h", label = "5-hour", durationMs = 18000000, resetsAt = 2000 },
					amount = { used = 3.5, limit = 14, usedFraction = 0.25, unit = "credits" },
					status = "ok",
				},
				{
					id = "commandcode:7d",
					label = "Weekly limit",
					window = { id = "7d", label = "Weekly", durationMs = 604800000, resetsAt = 9000 },
					amount = { used = 7, limit = 35, usedFraction = 0.2, unit = "credits" },
					status = "ok",
				},
				{
					id = "commandcode:balance",
					label = "Credit balance",
					amount = { remaining = 56.5, unit = "credits" },
					status = "ok",
				},
			},
			metadata = { planType = "pro" },
		},
	},
}

do
	local snap = usage.normalize(COMMAND_CODE)
	local prov = snap.providers[1]
	eq("commandcode: one provider", #snap.providers, 1)
	eq("commandcode: display name", prov and prov.name, "Command Code")
	eq("commandcode: three limits", prov and #prov.limits, 3)

	local fiveHour = prov and prov.limits[1]
	eq("commandcode 5h: remaining fraction derived", fiveHour and fiveHour.remainingFraction, 0.75)
	eq("commandcode 5h: remaining derived", fiveHour and fiveHour.remaining, 10.5)
	eq("commandcode 5h: severity", fiveHour and usage.severity(fiveHour), "ok")

	local weekly = prov and prov.limits[2]
	eq("commandcode 7d: remaining fraction derived", weekly and weekly.remainingFraction, 0.8)
	eq("commandcode 7d: severity", weekly and usage.severity(weekly), "ok")

	local balance = prov and prov.limits[3]
	eq("commandcode balance: is a balance row", balance and balance.isBalance, true)
	eq("commandcode balance: no fraction", balance and balance.remainingFraction, nil)
	eq("commandcode balance: amount text", balance and balance.amountText, "56.50 credits")
	eq("commandcode balance: not a direct query", balance and balance.isDirect, nil)

	eq("commandcode: provider severity", prov and usage.providerWorst(prov), "ok")
	eq("commandcode: counts it as reported", snap.counts.reported, 1)
	eq("commandcode: no unknown providers", snap.counts.unknown, 0)
	-- One credential means one card, unnamed: a single-account provider keeps
	-- the plain provider key so nothing about it changes on screen.
	eq("commandcode: single account keeps the provider key", prov and prov.key, "commandcode")
	eq("commandcode: base key is the provider id", prov and prov.baseKey, "commandcode")
	eq("commandcode: single account not labelled", prov and prov.account, nil)
end

-- Switching the API key leaves the previous login in omp, so the same provider
-- reports once per credential. Those are two accounts, not duplicated windows:
-- each gets its own card, labelled with the login it belongs to.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "commandcode",
				fetchedAt = 900,
				limits = {
					{
						id = "commandcode:5h",
						label = "5-hour limit",
						window = { id = "5h", label = "5-hour", resetsAt = 2000 },
						amount = { used = 0.14, limit = 14, unit = "credits" },
						status = "ok",
					},
					{
						id = "commandcode:balance",
						label = "Credit balance",
						amount = { remaining = 0.06, unit = "credits" },
						status = "ok",
					},
				},
				metadata = { accountId = "acct-a", credentialId = 8, email = "a@example.com" },
			},
			{
				provider = "commandcode",
				fetchedAt = 950,
				limits = {
					{
						id = "commandcode:5h",
						label = "5-hour limit",
						window = { id = "5h", label = "5-hour", resetsAt = 3000 },
						amount = { used = 0.47, limit = 14, unit = "credits" },
						status = "ok",
					},
					{
						id = "commandcode:balance",
						label = "Credit balance",
						amount = { remaining = 73.66, unit = "credits" },
						status = "ok",
					},
				},
				metadata = { accountId = "acct-b", credentialId = 11, email = "b@example.com" },
			},
		},
	})
	eq("two accounts: one card each", #snap.providers, 2)
	local a = snap.providers[1]
	local b = snap.providers[2]
	eq("two accounts: first labelled", a and a.account, "a@example.com")
	eq("two accounts: second labelled", b and b.account, "b@example.com")
	eq("two accounts: shared base key", a and a.baseKey, "commandcode")
	check("two accounts: distinct card keys", a ~= nil and b ~= nil and a.key ~= b.key)
	eq("two accounts: first keeps only its rows", a and #a.limits, 2)
	eq("two accounts: first balance", a and a.limits[2].remaining, 0.06)
	eq("two accounts: second balance", b and b.limits[2].remaining, 73.66)
	check(
		"two accounts: limit keys never collide",
		a ~= nil and b ~= nil and a.limits[1].key ~= b.limits[1].key
	)
	eq("two accounts: counted per account", snap.counts.providers, 2)
	eq("two accounts: four limit rows", snap.counts.limits, 4)

	-- The catalog is keyed by provider id: both account cards get the count,
	-- and no third "catalog" card appears.
	local merged = usage.merge(snap, { { key = "commandcode", models = 112 } })
	eq("two accounts: catalog adds no card", #merged.providers, 2)
	eq("two accounts: models on first card", merged.providers[1].models, 112)
	eq("two accounts: models on second card", merged.providers[2].models, 112)
end

-- A provider listed as "no usage" while another credential still reports
-- quota keeps its quota rows: the inventory flag must not blank a live card.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "zai",
				limits = {
					{
						id = "zai:tokens:5h",
						label = "ZAI 5 Hours Token Quota",
						window = { id = "5h", label = "5 Hours", resetsAt = 5000 },
						amount = { remainingFraction = 0.4, unit = "tokens" },
						status = "ok",
					},
				},
			},
		},
		accountsWithoutUsage = { { provider = "zai", type = "api_key" } },
	})
	local merged = usage.merge(snap, { { key = "zai", models = 21 } })
	local prov = merged.providers[1]
	eq("no-usage flag: quota rows kept", prov and #prov.limits, 1)
	eq("no-usage flag: state stays reported", prov and prov.state, "reported")
	eq("no-usage flag: models attached", prov and prov.models, 21)
end

-- A provider that reports a remaining amount but no cap: no share can be
-- claimed, so the row shows the amount without a meter.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "acme",
				limits = {
					{ id = "acme:1", label = "Tokens", amount = { remaining = 42, unit = "tokens" } },
				},
			},
		},
	})
	local l = snap.providers[1].limits[1]
	eq("no cap: no fraction", l.remainingFraction, nil)
	eq("no cap: remaining kept", l.remaining, 42)
	eq("no cap: renders as an amount row", l.isBalance, true)
	eq("no cap: amount text", l.amountText, "42.00 tokens")
end

-- A provider reporting a fraction is untouched by the derivation.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "zai",
				limits = {
					{
						id = "zai:tokens:1w",
						label = "ZAI Weekly Token Quota",
						window = { id = "1w", label = "Weekly", resetsAt = 5000 },
						amount = { usedFraction = 0.85, remainingFraction = 0.15, unit = "tokens" },
						status = "ok",
					},
				},
			},
		},
	})
	local l = snap.providers[1].limits[1]
	eq("reported fraction kept", l.remainingFraction, 0.15)
	eq("reported fraction severity", usage.severity(l), "ok")
end

-- An empty balance means the provider is spent, not fine.
do
	local l = { key = "x", label = "余额", status = "", isBalance = true, remaining = 0 } :: usage.Limit
	eq("empty balance: exhausted", usage.severity(l), "exhausted")
	local funded = { key = "y", label = "余额", status = "", isBalance = true, remaining = 5 } :: usage.Limit
	eq("funded balance: ok", usage.severity(funded), "ok")
end

-- Product names that must not be truncated in the status line.
do
	eq("short name: Kimi Code kept whole", usage.shortProviderName("Kimi Code"), "Kimi Code")
	eq("short name: Command Code kept whole", usage.shortProviderName("Command Code"), "Command Code")
	eq("short name: MiniMax CN truncated", usage.shortProviderName("MiniMax CN"), "MiniMax")
end

-- omp's throttled lookup shows up as one synthetic retry-after window; the
-- host must still ask the provider directly instead of trusting it.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "minimax-code-cn",
				fetchedAt = 900,
				limits = {
					{
						id = "retry-after",
						label = "Usage limit",
						amount = { usedFraction = 1, unit = "unknown" },
						window = { id = "retry-after", label = "Retry-after", resetsAt = 5000 },
						status = "exhausted",
					},
				},
			},
		},
	})
	eq("retry-after is a placeholder", usage.isPlaceholder(snap.providers[1]), true)
end

do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "zai",
				limits = {
					{
						id = "zai:tokens:5h",
						label = "ZAI 5 Hours Token Quota",
						window = { id = "5h", label = "5 Hours", resetsAt = 5000 },
						amount = { remainingFraction = 0.4, unit = "tokens" },
						status = "ok",
					},
				},
			},
		},
	})
	eq("real window is not a placeholder", usage.isPlaceholder(snap.providers[1]), false)
end

-- Kimi Code reports its weekly pool twice: the legacy usage field names the
-- window "7d", the ratio pool names it "limit_7d". Both are the same weekly
-- quota, so the panel must show one weekly row, not two.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "kimi-code",
				fetchedAt = 900,
				limits = {
					{
						id = "kimi-code:0",
						label = "Weekly limit",
						scope = { provider = "kimi-code", windowId = "7d", shared = true },
						window = { id = "7d", label = "7 Day", resetsAt = 7000 },
						amount = { limit = 100, used = 0, remaining = 100, usedFraction = 0, remainingFraction = 1, unit = "unknown" },
						status = "ok",
					},
					{
						id = "kimi-code:1",
						label = "5h limit",
						scope = { provider = "kimi-code", windowId = "5h", shared = true },
						window = { id = "5h", label = "5h limit", resetsAt = 5000 },
						amount = { limit = 100, used = 0, remaining = 100, usedFraction = 0, remainingFraction = 1, unit = "unknown" },
						status = "ok",
					},
					{
						id = "kimi-code:2",
						label = "limit_7d",
						scope = { provider = "kimi-code", windowId = "limit_7d", shared = true },
						window = { id = "limit_7d", label = "limit_7d", resetsAt = 7000 },
						amount = { limit = 100, used = 0.49, remaining = 99.51, usedFraction = 0.0049, remainingFraction = 0.9951, unit = "percent" },
						status = "ok",
					},
					{
						id = "kimi-code:3",
						label = "Monthly total",
						scope = { provider = "kimi-code", windowId = "limit_month_total", shared = true },
						window = { id = "limit_month_total", label = "Monthly total", resetsAt = 90000 },
						amount = { limit = 100, used = 0.2, remaining = 99.8, usedFraction = 0.002, remainingFraction = 0.998, unit = "percent" },
						status = "ok",
					},
					{
						id = "kimi-code:4",
						label = "Monthly code",
						scope = { provider = "kimi-code", windowId = "limit_month_code", shared = true },
						window = { id = "limit_month_code", label = "Monthly code", resetsAt = 90000 },
						amount = { limit = 100, used = 0.2, remaining = 99.8, usedFraction = 0.002, remainingFraction = 0.998, unit = "percent" },
						status = "ok",
					},
				},
			},
		},
	})
	local prov = snap.providers[1]
	eq("kimi: weekly pool listed once", #prov.limits, 4)
	local weekly = prov.limits[1]
	eq("kimi: weekly label", weekly.label, "Weekly limit")
	eq("kimi: weekly window name", weekly.windowLabel, "7 Day")
	eq("kimi: weekly keeps the tighter reading", weekly.remainingFraction, 0.9951)
	eq("kimi: monthly total label", prov.limits[3].label, "Monthly total")
	eq("kimi: monthly code label", prov.limits[4].label, "Monthly code")
	check("kimi: monthly windows stay separate", prov.limits[3].key ~= prov.limits[4].key)
end

-- Kimi's monthly pool is shared by every Kimi feature, so the total row and
-- the Kimi Code row cover different scopes of it. Their names must say so,
-- or the panel reads as one quota shown twice.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "kimi-code",
				limits = {
					{
						id = "kimi-code:3",
						label = "Monthly total",
						window = { id = "limit_month_total", label = "Monthly total", resetsAt = 90000 },
						amount = { limit = 100, used = 2.62, remaining = 97.38, remainingFraction = 0.9738, unit = "percent" },
						status = "ok",
					},
					{
						id = "kimi-code:4",
						label = "Monthly code",
						window = { id = "limit_month_code", label = "Monthly code", resetsAt = 90000 },
						amount = { limit = 100, used = 2.62, remaining = 97.38, remainingFraction = 0.9738, unit = "percent" },
						status = "ok",
					},
				},
			},
		},
	})
	local prov = snap.providers[1]
	eq("kimi: monthly total kept", #prov.limits, 2)
	eq("kimi: monthly total scope", prov.limits[1].windowLabel, "all Kimi features")
	eq("kimi: monthly code scope", prov.limits[2].windowLabel, "Kimi Code only")
end

-- Merging is table-driven: only a provider whose window table says two ids
-- are one window gets collapsed. Z.AI meters features and tokens under the
-- same window id, and both must stay visible.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "zai",
				limits = {
					{
						id = "zai:features:zread:1mo",
						label = "ZAI Zread Quota",
						scope = { provider = "zai", windowId = "1mo", shared = false, tier = "zread" },
						window = { id = "1mo", label = "Monthly", resetsAt = 5000 },
						amount = { limit = 1000, used = 10, remaining = 990, remainingFraction = 0.99, unit = "requests" },
						status = "ok",
					},
					{
						id = "zai:tokens:1mo",
						label = "ZAI Monthly Token Quota",
						scope = { provider = "zai", windowId = "1mo", shared = true },
						window = { id = "1mo", label = "Monthly", resetsAt = 5000 },
						amount = { limit = 1000, used = 20, remaining = 980, remainingFraction = 0.98, unit = "tokens" },
						status = "ok",
					},
				},
			},
		},
	})
	eq("zai: tiered windows stay apart", #snap.providers[1].limits, 2)
end

-- omp lists a credential it disabled next to the reports of the provider's
-- other logins. One Kimi Code login can be an API key that still reports
-- quota while another is an OAuth login whose refresh token was revoked;
-- the entry must say which login it is, or the panel reads as one account
-- that is fine and dead at once.
do
	local snap = usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = "kimi-code",
				fetchedAt = 900,
				limits = {
					{
						id = "kimi-code:1",
						label = "5h limit",
						window = { id = "5h", label = "5h limit", resetsAt = 5000 },
						amount = { remainingFraction = 0.23, remaining = 23, unit = "unknown" },
						status = "ok",
					},
				},
				metadata = { endpoint = "https://api.kimi.com/coding/v1/usages" },
			},
		},
		disabledCredentials = {
			{
				id = 7,
				provider = "kimi-code",
				type = "oauth",
				cause = "oauth refresh failed: invalid_grant",
				accountId = "d65bm52m52tc031js7o0",
				disabledAtMs = 900,
			},
		},
	})
	local d = snap.disabled[1]
	eq("disabled: kind kept", d and d.kind, "oauth")
	eq("disabled: account shortened like a card label", d and d.account, "d65bm52m")
	eq("disabled: cause kept", d and d.cause, "oauth refresh failed: invalid_grant")
	eq("disabled: time kept", d and d.at, 900)
	eq("disabled: counted", snap.counts.disabled, 1)
	-- The dead login is not the reporting one: one quota card, as before.
	eq("disabled: quota card stays one account", #snap.providers, 1)

	-- No account id: the credential id stands in, as on a quota card.
	local anon = usage.normalize({
		generatedAt = 1000,
		reports = {},
		disabledCredentials = { { id = 3, provider = "acme", type = "api_key", cause = "key revoked" } },
	}).disabled[1]
	eq("disabled: no account id falls back to the credential id", anon and anon.account, "#3")
	eq("disabled: api key kind kept", anon and anon.kind, "api_key")
	eq("disabled: no time stays nil", anon and anon.at, nil)
end

print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then
	error("usage tests failed")
end
