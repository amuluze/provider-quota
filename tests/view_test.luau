--!strict
-- Regression tests for the quota panel's rendering (view.luau).
--
-- Run: luau tests/view_test.luau
--
-- The panel must not say the same thing twice: a provider that names its
-- window and its quota the same way ("Monthly total · Monthly total"), and
-- a share that is repeated as an unnamed or percentage count ("100 unknown",
-- "100 percent"). A row also names the login it is about: a provider with
-- one dead login and another that still reports quota must not read as one
-- account that is both.

local usage = require("../usage")
local view = require("../view")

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

-- A stand-in for tern.ui that records what the panel draws, so the test can
-- read the rendered rows instead of the snapshot behind them.
local function flat(parts: any): string
	if type(parts) == "string" then
		return parts
	end
	local out: { string } = {}
	for _, p in parts do
		table.insert(out, p.text)
	end
	return table.concat(out, "")
end

local function mkUi()
	local ui: any = {}
	function ui.span(t: string, _s: string?)
		return { text = t }
	end
	function ui.text(parts: any)
		return { text = flat(parts) }
	end
	function ui.table(_cols: any, rows: any)
		return { rows = rows }
	end
	function ui.card(head: any, children: any, props: any)
		return { head = head, children = children, p = props }
	end
	function ui.col(children: any)
		return { children = children }
	end
	function ui.row(children: any)
		return { children = children }
	end
	function ui.stats(items: any)
		return { items = items }
	end
	function ui.badge(text: string)
		return { text = text }
	end
	return ui
end

-- The rendered rows of the provider card, as { label, left } pairs.
type Row = { label: string, left: string }

local function rowsOf(snap: usage.Snapshot): { Row }
	local out: { Row } = {}
	local rendered = view.render({ snapshot = snap }, 1000, mkUi())
	for _, node in rendered.main.children do
		for _, child in (node.children or {}) do
			if child.rows ~= nil then
				for _, row in child.rows do
					table.insert(out, { label = flat(row[1]), left = flat(row[3]) })
				end
			end
		end
	end
	return out
end

local function snapshotWith(provider: string, limits: { any }): usage.Snapshot
	return usage.normalize({
		generatedAt = 1000,
		reports = {
			{
				provider = provider,
				fetchedAt = 900,
				limits = limits,
			},
		},
	})
end

-- The window name repeats the label when both are the provider's own name
-- for the same window.
do
	local rows = rowsOf(snapshotWith("zai", {
		{
			id = "zai:zread:1mo",
			label = "Monthly",
			window = { id = "1mo", label = "Monthly", resetsAt = 5000 },
			amount = { limit = 100, remaining = 99.8, remainingFraction = 0.998, unit = "percent" },
			status = "ok",
		},
	}))
	eq("row keeps one name", rows[1].label, "Monthly")
	eq("percent count not repeated", rows[1].left, "99%")
end

-- Kimi's two monthly pools cover different scopes of one shared pool, so
-- each row states which scope it measures.
do
	local rows = rowsOf(snapshotWith("kimi-code", {
		{
			id = "kimi-code:3",
			label = "Monthly total",
			window = { id = "limit_month_total", label = "Monthly total", resetsAt = 5000 },
			amount = { limit = 100, remaining = 99.8, remainingFraction = 0.998, unit = "percent" },
			status = "ok",
		},
		{
			id = "kimi-code:4",
			label = "Monthly code",
			window = { id = "limit_month_code", label = "Monthly code", resetsAt = 5000 },
			amount = { limit = 100, remaining = 99.8, remainingFraction = 0.998, unit = "percent" },
			status = "ok",
		},
	}))
	eq("monthly total states its scope", rows[1].label, "Monthly total · all Kimi features")
	eq("monthly code states its scope", rows[2].label, "Monthly code · Kimi Code only")
end

-- A window name that adds something is still shown.
do
	local rows = rowsOf(snapshotWith("kimi-code", {
		{
			id = "kimi-code:0",
			label = "Weekly limit",
			window = { id = "7d", label = "7 Day", resetsAt = 5000 },
			amount = { limit = 100, remaining = 97, remainingFraction = 0.97, unit = "percent" },
			status = "ok",
		},
	}))
	eq("weekly row names the window", rows[1].label, "Weekly limit · 7 Day")
end

-- A count without a unit has no unit to be a count of; a named one does.
do
	local rows = rowsOf(snapshotWith("kimi-code", {
		{
			id = "kimi-code:1",
			label = "5h limit",
			window = { id = "5h", label = "5h", resetsAt = 5000 },
			amount = { limit = 100, remaining = 98, remainingFraction = 0.98, unit = "unknown" },
			status = "ok",
		},
	}))
	local zaiRows = rowsOf(snapshotWith("zai", {
		{
			id = "zai:zread:1mo",
			label = "ZAI Zread Quota",
			window = { id = "1mo", label = "Monthly", resetsAt = 5000 },
			amount = { limit = 1000, remaining = 990, remainingFraction = 0.99, unit = "requests" },
			status = "ok",
		},
	}))
	eq("unnamed count dropped", rows[1].left, "98%")
	eq("named count kept", zaiRows[1].left, "99%990 requests")
end

-- omp lists a credential it disabled beside the reports of the provider's
-- other logins: one Kimi Code login is an API key that still reports quota,
-- another is an OAuth login whose refresh token was revoked. Both labelled
-- "Kimi Code", the panel reads as one account that is fine and dead at once.
local KIMI_QUOTA = {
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
}

local KIMI_OAUTH_DEAD = {
	id = 7,
	provider = "kimi-code",
	type = "oauth",
	cause = "oauth refresh failed: invalid_grant",
	accountId = "d65bm52m52tc031js7o0",
	disabledAtMs = 900,
}

local function withDisabled(reports: { any }, disabled: { any }): usage.Snapshot
	return usage.normalize({ generatedAt = 1000, reports = reports, disabledCredentials = disabled })
end

-- The card carrying a props key, as its head text and its text lines.
local function cardOf(snap: usage.Snapshot, key: string): { head: string, lines: { string } }?
	local rendered = view.render({ snapshot = snap }, 1000, mkUi())
	for _, node in rendered.main.children do
		local p = node.p
		if type(p) == "table" and p.key == key then
			local lines: { string } = {}
			for _, child in node.children do
				table.insert(lines, child.text)
			end
			return { head = flat(node.head), lines = lines }
		end
	end
	return nil
end

do
	local snap = withDisabled({ KIMI_QUOTA }, { KIMI_OAUTH_DEAD })
	local quota = cardOf(snap, "p:kimi-code")
	local relogin = cardOf(snap, "disabled")
	eq("dead beside working: quota card points at the dead login", quota and quota.head, "Kimi Code · 另 1 个凭据已失效 · 推荐")
	eq(
		"dead beside working: row names the dead login",
		relogin and relogin.lines[1],
		"Kimi Code · OAuth 账号 d65bm52m · oauth refresh failed: invalid_grant · 刚刚"
	)
	eq(
		"dead beside working: row defers to the working login",
		relogin and relogin.lines[2],
		"该供应商另有 1 个可用账号，额度卡来自它。"
	)
	eq("dead beside working: no re-login ask", relogin and #relogin.lines, 2)
end

-- No working login left: the row asks for the re-login and names the
-- provider, so several rows never share one ambiguous "该供应商".
do
	local snap = withDisabled({}, { KIMI_OAUTH_DEAD })
	local relogin = cardOf(snap, "disabled")
	check("dead alone: no quota card", cardOf(snap, "p:kimi-code") == nil)
	eq(
		"dead alone: row names the dead login",
		relogin and relogin.lines[1],
		"Kimi Code · OAuth 账号 d65bm52m · oauth refresh failed: invalid_grant · 刚刚"
	)
	eq("dead alone: asks to re-login", relogin and relogin.lines[2], "在终端重新登录 Kimi Code 后按 r 刷新。")

	-- Two dead logins, one of a provider that still works through another
	-- login: only the other one is asked for.
	local mixed = withDisabled({ KIMI_QUOTA }, {
		{ id = 2, provider = "anthropic", type = "oauth", cause = "refresh failed", disabledAtMs = 900 },
		KIMI_OAUTH_DEAD,
	})
	local card = cardOf(mixed, "disabled")
	eq("mixed: orphan row", card and card.lines[1], "Anthropic · OAuth 账号 #2 · refresh failed · 刚刚")
	eq("mixed: working provider's row defers", card and card.lines[3], "该供应商另有 1 个可用账号，额度卡来自它。")
	eq("mixed: asks only the orphan", card and card.lines[4], "在终端重新登录 Anthropic 后按 r 刷新。")
end

print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then
	error("view tests failed")
end
