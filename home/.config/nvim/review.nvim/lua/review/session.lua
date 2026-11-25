local discovery = require("review.discovery")
local git = require("review.git")
local M = {}
local unavailable

local function disk(path)
	local stat = vim.uv.fs_lstat(path)
	if stat and stat.type == "link" then
		return vim.uv.fs_readlink(path) or ""
	end
	local fd = io.open(path, "rb")
	if not fd then
		return ""
	end
	local text = fd:read("*a") or ""
	fd:close()
	return text
end

local function mode(path)
	local stat = vim.uv.fs_lstat(path)
	if not stat then
		return "000000"
	end
	if stat.type == "link" then
		return "120000"
	end
	if stat.type == "directory" then
		return "160000"
	end
	return bit.band(stat.mode, 73) ~= 0 and "100755" or "100644"
end

local function current(file)
	local path = file._dir .. "/" .. file.path
	if mode(path) ~= "120000" then
		for _, buf in ipairs(vim.api.nvim_list_bufs()) do
			if vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_name(buf) == path then
				local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
				if
					#lines == 1
					and lines[1] == ""
					and vim.api.nvim_buf_call(buf, function()
						return vim.fn.wordcount().bytes
					end) == 0
				then
					return ""
				end
				for i, line in ipairs(lines) do
					lines[i] = line:gsub("\n", "\0")
				end
				local separator = vim.bo[buf].fileformat == "dos" and "\r\n"
					or (vim.bo[buf].fileformat == "mac" and "\r" or "\n")
				local text = table.concat(lines, separator)
				return text .. (vim.bo[buf].endofline and separator or "")
			end
		end
	end
	return disk(path)
end

local function refs(dir, target)
	if not target or target == "" or target == "worktree" then
		local head, err = git.resolve(dir, "HEAD")
		if head then
			return head, "worktree"
		end
		local symbolic = git.output(dir, { "symbolic-ref", "-q", "HEAD" })
		if not symbolic or git.run(dir, { "show-ref", "--verify", "--quiet", vim.trim(symbolic) }).code ~= 1 then
			error("Cannot resolve repository HEAD: " .. (err or "invalid reference"), 0)
		end
		return git.empty_tree(dir), "worktree"
	end
	local left, separator, right = target:match("^(.-)(%.%.%.?)(.-)$")
	if not left then
		local base, err = git.resolve(dir, target)
		return base, "worktree", err
	end
	local a, err = git.resolve(dir, left ~= "" and left or "HEAD")
	if not a then
		return nil, nil, err
	end
	local b
	b, err = git.resolve(dir, right ~= "" and right or "HEAD")
	if not b then
		return nil, nil, err
	end
	if separator == "..." then
		local merge
		merge, err = git.output(dir, { "merge-base", a, b })
		if not merge then
			return nil, nil, err
		end
		a = vim.trim(merge)
	end
	return a, b
end

local function root_path(repo, path)
	return repo.path == "." and path or repo.path .. "/" .. path
end

local function files(repo, s)
	local object_dir = git.location(repo)
	local args = {
		"diff",
		"--raw",
		"-z",
		"--no-abbrev",
		"-M",
		"--no-ext-diff",
		"--no-textconv",
		"--ignore-submodules=none",
		repo.base,
	}
	if repo.target ~= "worktree" then
		args[#args + 1] = repo.target
	end
	args[#args + 1] = "--"
	local out, err = git.output(object_dir, args)
	if not out then
		unavailable(s, repo, "Diff unavailable: " .. err)
		for index, arg in ipairs(args) do
			if arg == "--ignore-submodules=none" then
				args[index] = "--ignore-submodules=all"
			end
		end
		out = git.output(object_dir, args)
		if not out then
			return
		end
		repo._gitlink_fallback = true
	end
	local parts = vim.split(out, "\0", { plain = true, trimempty = true })
	local entries, i = {}, 1
	while i <= #parts do
		local bm, tm, bo, to, status = parts[i]:match("^:(%d+) (%d+) (%x+) (%x+) (%a)%d*$")
		if not status then
			error("Invalid Git raw diff record: " .. parts[i], 0)
		end
		local path, old_path = parts[i + 1]
		if status == "R" or status == "C" then
			old_path, path = path, parts[i + 2]
			i = i + 1
		end
		entries[#entries + 1] = {
			path = path,
			old_path = old_path,
			status = status,
			base_mode = bm,
			target_mode = tm,
			base_object = bo,
			target_object = to,
		}
		i = i + 2
	end
	if repo.target == "worktree" then
		local deleted = {}
		for _, entry in ipairs(entries) do
			if entry.status == "D" then
				deleted[entry.path] = entry
			end
		end
		local untracked = git.output(repo.dir, { "ls-files", "--others", "--exclude-standard", "-z" }) or ""
		for path in untracked:gmatch("[^%z]+") do
			local target_mode = mode(repo.dir .. "/" .. path)
			if target_mode ~= "160000" then
				if deleted[path] then
					local entry = deleted[path]
					entry.target_mode = target_mode
					entry.status = entry.base_mode:sub(1, 3) == target_mode:sub(1, 3) and "M" or "T"
					entry._recreated = true
				else
					entries[#entries + 1] =
						{ path = path, status = "A", base_mode = "000000", target_mode = target_mode }
				end
			end
		end
	end
	for _, f in ipairs(entries) do
		f.repo, f.root_path, f.base, f.target, f._dir =
			repo.path, root_path(repo, f.path), repo.base, repo.target, repo.dir
		f.kind = (f.base_mode == "160000" or f.target_mode == "160000") and "submodule" or "file"
		if f.kind == "submodule" then
			f.base_content = f.base_mode == "160000" and ("Subproject commit " .. f.base_object .. "\n") or ""
			local sha = f.target_object
			if repo.target == "worktree" and vim.uv.fs_stat(repo.dir .. "/" .. f.path .. "/.git") then
				sha = git.resolve(repo.dir .. "/" .. f.path, "HEAD") or sha
			end
			f.target_content = f.target_mode == "160000" and ("Subproject commit " .. sha .. "\n") or ""
			f.binary = false
		end
		f._object_dir = object_dir
		local unchanged = false
		if f._recreated and f.base_mode == f.target_mode then
			local hash = git.output(repo.dir, { "hash-object", "--no-filters", "--", repo.dir .. "/" .. f.path })
			unchanged = hash and vim.trim(hash) == f.base_object
		end
		if not unchanged then
			s.files[#s.files + 1] = f
		end
		f._recreated = nil
	end
end

local function links(repo, revision)
	local result = {}
	local dir = git.location(repo)
	local args = revision == "worktree" and { "ls-files", "--stage", "-z" } or { "ls-tree", "-r", "-z", revision }
	local out = git.output(dir, args) or ""
	for record in out:gmatch("[^%z]+") do
		local sha, path
		if revision == "worktree" then
			sha, path = record:match("^160000 (%x+) %d\t(.*)$")
		else
			sha, path = record:match("^160000 commit (%x+)\t(.*)$")
		end
		if path then
			result[path] = sha
		end
	end
	return result
end

local function storage(parent, path)
	local dir = git.location(parent)
	local name = path
	for _, revision in ipairs { parent.base, parent.target == "worktree" and "" or parent.target } do
		local args = { "config", "-z" }
		if revision == "" then
			vim.list_extend(args, { "--file", parent.dir .. "/.gitmodules" })
		else
			vim.list_extend(args, { "--blob", revision .. ":.gitmodules" })
		end
		vim.list_extend(args, { "--get-regexp", "^submodule\\..*\\.path$" })
		local config = git.output(dir, args) or ""
		local matched = false
		for record in config:gmatch("[^%z]+") do
			local key, value = record:match("^(.-)\n(.*)$")
			if value == path then
				name = key:match("^submodule%.(.*)%.path$") or path
				matched = true
				break
			end
		end
		if matched then
			break
		end
	end
	local location = git.output(dir, { "rev-parse", "--path-format=absolute", "--git-path", "modules/" .. name })
	if location and vim.uv.fs_stat(vim.trim(location)) then
		return vim.trim(location)
	end
end

unavailable = function(s, repo, message)
	s.warnings[#s.warnings + 1] = repo.path .. ": " .. message
	s.files[#s.files + 1] = {
		repo = repo.path,
		path = "[unavailable]",
		root_path = root_path(repo, "[unavailable]"),
		status = "!",
		base_content = "",
		target_content = "",
		binary = false,
		kind = "unavailable",
		message = message,
		base = repo.base,
		target = repo.target,
		_dir = repo.dir,
	}
end

function M.build(cwd, target, opts)
	local found = discovery.discover(cwd, opts and opts.discovery)
	local s = {
		root = found.root,
		repos = {},
		files = {},
		comments = {},
		reviewed = {},
		warnings = found.warnings,
		_cwd = cwd,
		_target = target,
		_opts = opts,
	}
	local seen = {}
	local visit
	local function visit_repo(repo)
		if seen[repo.path] then
			return
		end
		seen[repo.path] = true
		s.repos[#s.repos + 1] = repo
		local dir = git.location(repo)
		if repo.target == "worktree" and not vim.uv.fs_stat(repo.dir .. "/.git") then
			unavailable(s, repo, "Submodule is not initialized")
			return
		end
		if git.run(dir, { "cat-file", "-e", repo.base .. "^{tree}" }).code ~= 0 then
			unavailable(s, repo, "Base object is unavailable: " .. repo.base)
			return
		end
		if repo.target ~= "worktree" and git.run(dir, { "cat-file", "-e", repo.target .. "^{tree}" }).code ~= 0 then
			unavailable(s, repo, "Target object is unavailable: " .. repo.target)
			return
		end
		files(repo, s)
		local before, after = links(repo, repo.base), links(repo, repo.target)
		local paths = {}
		for path in pairs(before) do
			paths[path] = true
		end
		for path in pairs(after) do
			paths[path] = true
		end
		local children, jobs = {}, {}
		for _, path in ipairs(vim.tbl_keys(paths)) do
			local child = { path = root_path(repo, path), dir = repo.dir .. "/" .. path, parent = repo.path }
			local initialized = vim.uv.fs_stat(child.dir .. "/.git") ~= nil
			if initialized or before[path] ~= after[path] then
				children[#children + 1] = child
				jobs[#jobs + 1] = function()
					local ok, err = pcall(function()
						child._git_dir = not initialized and storage(repo, path) or nil
						child.base = before[path] or git.empty_tree(dir)
						child.target = after[path] or git.empty_tree(dir)
						if repo.target == "worktree" and after[path] then
							child.target = "worktree"
						end
						if not initialized and not child._git_dir then
							s.repos[#s.repos + 1] = child
							seen[child.path] = true
							unavailable(s, child, "Submodule objects are unavailable")
						else
							visit(child)
						end
					end)
					if not ok then
						if not seen[child.path] then
							s.repos[#s.repos + 1] = child
							seen[child.path] = true
						end
						unavailable(s, child, "Submodule unavailable: " .. tostring(err))
					end
					local child_changed = before[path] ~= after[path]
					if repo._gitlink_fallback and not child_changed then
						for _, file in ipairs(s.files) do
							if file.repo == child.path or file.repo:sub(1, #child.path + 1) == child.path .. "/" then
								child_changed = true
								break
							end
						end
					end
					if repo._gitlink_fallback and child_changed then
						local target_sha = after[path]
						if repo.target == "worktree" and initialized and target_sha then
							target_sha = git.resolve(child.dir, "HEAD") or target_sha
						end
						s.files[#s.files + 1] = {
							repo = repo.path,
							path = path,
							root_path = child.path,
							kind = "submodule",
							binary = false,
							status = not before[path] and "A" or (not after[path] and "D" or "M"),
							base = repo.base,
							target = repo.target,
							base_object = before[path],
							target_object = target_sha,
							base_mode = before[path] and "160000" or "000000",
							target_mode = after[path] and "160000" or "000000",
							base_content = before[path] and ("Subproject commit " .. before[path] .. "\n") or "",
							target_content = target_sha and ("Subproject commit " .. target_sha .. "\n") or "",
							_dir = repo.dir,
						}
					end
				end
			end
		end
		for index, result in ipairs(git.parallel(jobs)) do
			if not result.ok then
				local child = children[index]
				if not seen[child.path] then
					s.repos[#s.repos + 1] = child
					seen[child.path] = true
				end
				unavailable(s, child, "Submodule unavailable: " .. tostring(result.value))
			end
		end
	end
	visit = function(repo)
		local ok, err = pcall(visit_repo, repo)
		if not ok then
			unavailable(s, repo, "Repository unavailable: " .. tostring(err))
		end
	end
	local tasks, independent = {}, {}
	for _, repo in ipairs(found.repos) do
		if not repo.parent then
			independent[#independent + 1] = repo
			tasks[#tasks + 1] = function()
				local err
				repo.base, repo.target, err = refs(repo.dir, target)
				if repo.base then
					visit(repo)
				else
					s.warnings[#s.warnings + 1] = repo.path .. ": " .. (err or "Cannot resolve revision")
				end
			end
		end
	end
	for index, result in ipairs(git.parallel(tasks)) do
		if not result.ok then
			local repo = independent[index]
			if not seen[repo.path] then
				s.repos[#s.repos + 1] = repo
				seen[repo.path] = true
			end
			unavailable(s, repo, "Repository unavailable: " .. tostring(result.value))
		end
	end
	table.sort(s.repos, function(a, b)
		return a.path < b.path
	end)
	M.sort_files(s.files)
	return s
end

function M.sort_files(files)
	table.sort(files, function(a, b)
		if a.repo ~= b.repo then
			return a.repo < b.repo
		end
		return a.path < b.path
	end)
	return files
end

function M.load_file(file)
	if not file._dir or file.kind ~= "file" then
		return file
	end
	local function blob(revision, path, file_mode)
		if file_mode == "000000" then
			return ""
		end
		local text, err = git.output(file._object_dir or file._dir, { "show", revision .. ":" .. path })
		if not text then
			error(err, 0)
		end
		return text
	end
	local ok, err = pcall(function()
		if file.base_content == nil then
			file.base_content = blob(file.base, file.old_path or file.path, file.base_mode)
		end
		if file.target == "worktree" then
			file.target_content = current(file)
		elseif file.target_content == nil then
			file.target_content = blob(file.target, file.path, file.target_mode)
		end
		file.binary = file.base_content:find("\0", 1, true) ~= nil or file.target_content:find("\0", 1, true) ~= nil
	end)
	if not ok then
		file.kind, file.status, file.message = "unavailable", "!", tostring(err)
		file.base_content, file.target_content, file.binary = "", "", false
	end
	return file
end

function M.hash(file)
	M.load_file(file)
	local content = file.target_content
	local target_mode = file.target_mode
	if file.target == "worktree" and file.kind == "file" then
		content = current(file)
		target_mode = mode(file._dir .. "/" .. file.path)
	elseif file.target == "worktree" and file.kind == "submodule" then
		local path = file._dir .. "/" .. file.path
		local sha = vim.uv.fs_stat(path .. "/.git") and git.resolve(path, "HEAD") or nil
		content = sha and ("Subproject commit " .. sha .. "\n") or ""
		target_mode = mode(path)
	end
	return vim.fn.sha256(vim.json.encode { file.base_content, content, file.base_mode or "", target_mode or "" })
end

function M.is_reviewed(s, file)
	return s.reviewed[file.root_path] ~= nil and s.reviewed[file.root_path] == M.hash(file)
end

function M.toggle_reviewed(s, file)
	if M.is_reviewed(s, file) then
		s.reviewed[file.root_path] = nil
	else
		s.reviewed[file.root_path] = M.hash(file)
	end
	return M.is_reviewed(s, file)
end

function M.refresh(s)
	local selected = s.ui and s.files[s.ui.index]
	local fresh = M.build(s._cwd, s._target, s._opts)
	local previous = {}
	for _, file in ipairs(s.files) do
		previous[file.root_path] = file
	end
	for _, file in ipairs(fresh.files) do
		local old = previous[file.root_path]
		if old and old.kind == file.kind and old.base == file.base and old.old_path == file.old_path then
			file.base_content = old.base_content
			if file.target ~= "worktree" and old.target == file.target then
				file.target_content, file.binary = old.target_content, old.binary
			end
		end
	end
	fresh.comments, fresh.reviewed = s.comments, s.reviewed
	for key, value in pairs(fresh) do
		s[key] = value
	end
	if selected then
		s.ui.index = math.min(s.ui.index, #s.files)
		for index, file in ipairs(s.files) do
			if file.root_path == selected.root_path then
				s.ui.index = index
				break
			end
		end
	end
	return s
end

return M
