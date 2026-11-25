local T = { tests = {}, roots = {} }
function T.test(name, fn)
	table.insert(T.tests, { name, fn })
end
function T.eq(actual, expected)
	assert(vim.deep_equal(actual, expected), "expected " .. vim.inspect(expected) .. ", got " .. vim.inspect(actual))
end
function T.ok(value, message)
	assert(value, message or "expected truthy value")
end
function T.fixture()
	local root = vim.fn.tempname()
	vim.fn.mkdir(root, "p")
	table.insert(T.roots, root)
	return root
end
vim.env.GIT_CONFIG_GLOBAL = "/dev/null"
vim.env.GIT_CONFIG_NOSYSTEM = "1"
vim.env.GIT_AUTHOR_NAME = "Review Tests"
vim.env.GIT_AUTHOR_EMAIL = "review@example.invalid"
vim.env.GIT_COMMITTER_NAME = vim.env.GIT_AUTHOR_NAME
vim.env.GIT_COMMITTER_EMAIL = vim.env.GIT_AUTHOR_EMAIL
vim.env.XDG_DATA_HOME = T.fixture()
local directory = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
for _, name in ipairs { "core", "backend", "ui" } do
	local path = directory .. "/" .. name .. ".lua"
	if vim.uv.fs_stat(path) then
		dofile(path)(T)
	end
end
local failed = 0
local filter = vim.env.REVIEW_TEST
for _, test in ipairs(T.tests) do
	if not filter or test[1]:find(filter, 1, true) then
		local ok, err = xpcall(test[2], debug.traceback)
		print((ok and "PASS " or "FAIL ") .. test[1])
		if not ok then
			failed = failed + 1
			print(err)
		end
	end
end
for _, root in ipairs(T.roots) do
	vim.fn.delete(root, "rf")
end
print(string.format("%d registered tests, %d failures", #T.tests, failed))
vim.cmd(failed == 0 and "qa!" or "cquit 1")
