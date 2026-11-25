local git = require("review.git")
local M = {}

local function absolute(path)
	local value = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
	return value == "/" and value or value:gsub("/$", "")
end

function M.discover(cwd, opts)
	opts = vim.tbl_extend("force", require("review.config").get().discovery, opts or {})
	local root = absolute(cwd)
	local top = git.output(root, { "rev-parse", "--show-toplevel" })
	if top then
		root = vim.trim(top)
		while true do
			local parent = git.output(root, { "rev-parse", "--show-superproject-working-tree" })
			if not parent or vim.trim(parent) == "" then
				break
			end
			root = vim.trim(parent)
		end
	end
	local result = { root = root, repos = {}, warnings = {} }
	local skip, seen = {}, {}
	for _, name in ipairs(opts.skip) do
		skip[name] = true
	end
	skip[".git"] = true
	local max_depth = opts.max_depth
	local scan, add
	local function relative(dir)
		return dir == root and "." or dir:sub(#root + (root == "/" and 1 or 2))
	end
	add = function(dir, parent)
		if seen[dir] then
			return
		end
		seen[dir] = true
		local repo = { path = relative(dir), dir = dir, parent = parent }
		result.repos[#result.repos + 1] = repo
		local entries = git.output(dir, { "ls-files", "--stage", "-z" }) or ""
		local children, jobs = {}, {}
		for record in entries:gmatch("[^%z]+") do
			local path = record:match("^160000 %x+ %d\t(.*)$")
			if path then
				local child = dir .. "/" .. path
				if vim.uv.fs_stat(child .. "/.git") then
					children[#children + 1] = child
					jobs[#jobs + 1] = function()
						add(child, repo.path)
					end
				end
			end
		end
		for index, outcome in ipairs(git.parallel(jobs)) do
			if not outcome.ok then
				result.warnings[#result.warnings + 1] = relative(children[index]) .. ": " .. tostring(outcome.value)
			end
		end
		local untracked = git.output(dir, { "ls-files", "--others", "--exclude-standard", "--directory", "-z" }) or ""
		for path in untracked:gmatch("[^%z]+") do
			if path:sub(-1) == "/" then
				scan(dir .. "/" .. path:sub(1, -2), 0)
			end
		end
	end
	scan = function(dir, depth)
		if dir ~= root and skip[vim.fs.basename(dir)] then
			return
		end
		if vim.uv.fs_stat(dir .. "/.git") then
			add(dir)
			return
		end
		if depth >= max_depth then
			return
		end
		local handle = vim.uv.fs_scandir(dir)
		if not handle then
			return
		end
		while true do
			local name, kind = vim.uv.fs_scandir_next(handle)
			if not name then
				break
			end
			if kind == "directory" and not skip[name] then
				scan(dir .. "/" .. name, depth + 1)
			end
		end
	end
	if top then
		add(root)
	else
		scan(root, 0)
	end
	table.sort(result.repos, function(a, b)
		return a.path < b.path
	end)
	return result
end

return M
