--!strict
-- Regression tests for the MiniMax CN direct-query adapter (balances.luau).
--
-- Run: luau tests/minimax_test.luau
--
-- Live shape matters: `model_remains` carries a `general` text bucket and a
-- `video` bucket with its own 24h window. Percentages are what REMAINS, and
-- `current_*_status` 2 means exhausted even when the percentage is stale.

local balances = require("../balances")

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

local adapter = balances.adapters["minimax-code-cn"]
assert(adapter ~= nil, "minimax adapter registered")

-- The adapter decodes through the injected function; tests hand it the table
-- directly so no JSON encoder is needed.
local function parse(payload: any): { balances.LimitDraft }?
	local ok, rows = pcall(adapter.parse, "", function(_body: string): any
		return payload
	end)
	if not ok then
		return nil
	end
	return rows
end

local function window(total: number, used: number, remainingPct: number?, status: number?) : any
	return {
		current_interval_total_count = total,
		current_interval_usage_count = used,
		current_interval_status = status or 1,
		current_interval_remaining_percent = remainingPct,
	}
end

local function general(overrides: { [string]: any }?): any
	local m = {
		model_name = "general",
		start_time = 1796349600000,
		end_time = 1796367600000, -- 5h
		current_interval_total_count = 0,
		current_interval_usage_count = 0,
		current_interval_status = 1,
		current_interval_remaining_percent = 96,
		weekly_start_time = 1796313600000,
		weekly_end_time = 1796572800000,
		current_weekly_total_count = 0,
		current_weekly_usage_count = 0,
		current_weekly_status = 3,
		current_weekly_remaining_percent = 100,
	}
	for k, v in overrides or {} do
		m[k] = v
	end
	return m
end

local function video(remainingPct: number): any
	return {
		model_name = "video",
		start_time = 1796313600000,
		end_time = 1796400000000, -- 24h
		current_interval_total_count = 3,
		current_interval_usage_count = 0,
		current_interval_status = 1,
		current_interval_remaining_percent = remainingPct,
		weekly_start_time = 1796313600000,
		weekly_end_time = 1796572800000,
		current_weekly_total_count = 21,
		current_weekly_usage_count = 0,
		current_weekly_status = 1,
		current_weekly_remaining_percent = 100,
	}
end

local function envelope(models: { any }, statusCode: number?): any
	return {
		model_remains = models,
		base_resp = { status_code = statusCode or 0, status_msg = "success" },
	}
end

-- Live payload: general 96% / weekly unlimited, video 100%.
do
	local rows = parse(envelope({ general(), video(100) }))
	assert(rows ~= nil)
	eq("live: two windows", #(rows :: any), 2)
	local interval = (rows :: any)[1]
	local weekly = (rows :: any)[2]
	eq("live: interval label", interval.windowLabel, "5 小时")
	eq("live: interval remaining", interval.remainingFraction, 0.96)
	eq("live: interval reset from general", interval.resetsAt, 1796367600000)
	eq("live: weekly remaining", weekly.remainingFraction, 1)
end

-- The video bucket has its own quota; a lower video percentage must not
-- hijack the 5-hour text meter or its reset time.
do
	local rows = parse(envelope({ general(), video(10) }))
	assert(rows ~= nil)
	local interval = (rows :: any)[1]
	eq("video does not win the interval bar", interval.remainingFraction, 0.96)
	eq("video does not bring its reset", interval.resetsAt, 1796367600000)
end

-- Exhausted status outranks a stale percentage.
do
	local rows = parse(envelope({
		general({ current_interval_status = 2, current_interval_remaining_percent = 80 }),
	}))
	assert(rows ~= nil)
	eq("exhausted status wins", (rows :: any)[1].remainingFraction, 0)
end

-- A bucket outside the plan reports unlimited on both windows with zero
-- counters; rendering it as 100% would claim quota that does not exist.
do
	local rows = parse(envelope({
		general({
			current_interval_status = 3,
			current_weekly_status = 3,
			current_interval_remaining_percent = 100,
			current_weekly_remaining_percent = 100,
		}),
	}))
	eq("unavailable plan yields no rows", rows, nil)
end

-- Older responses omit the percent fields; the used/total counters still
-- carry the usage (china counts are USED amounts).
do
	local bucket = general({
		current_interval_total_count = 4,
		current_interval_usage_count = 1,
		current_weekly_total_count = 10,
		current_weekly_usage_count = 5,
		current_weekly_status = 1,
	})
	bucket.current_interval_remaining_percent = nil
	bucket.current_weekly_remaining_percent = nil
	local rows = parse(envelope({ bucket }))
	assert(rows ~= nil)
	eq("counts fallback: interval", (rows :: any)[1].remainingFraction, 0.75)
	eq("counts fallback: weekly", (rows :: any)[2].remainingFraction, 0.5)
end

-- Only a video bucket: derive the window length from its own span.
do
	local rows = parse(envelope({ video(100) }))
	assert(rows ~= nil)
	eq("video-only label from span", (rows :: any)[1].windowLabel, "24 小时")
end

-- An out-of-plan general bucket must not shadow a live video bucket.
do
	local rows = parse(envelope({
		general({
			current_interval_status = 3,
			current_weekly_status = 3,
			current_interval_remaining_percent = 100,
			current_weekly_remaining_percent = 100,
		}),
		video(100),
	}))
	assert(rows ~= nil)
	eq("live bucket wins over out-of-plan", (rows :: any)[1].windowLabel, "24 小时")
end

-- In-band failures arrive as HTTP 200, so base_resp is the real signal.
do
	eq("base_resp error rejected", parse(envelope({ general() }, 2049)), nil)
end

print(("\n%d passed, %d failed"):format(passed, failed))
if failed > 0 then
	error("minimax tests failed")
end
