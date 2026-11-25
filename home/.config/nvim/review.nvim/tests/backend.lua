local function command(dir, args)
	local cmd = { "git", "-C", dir }
	vim.list_extend(cmd, args)
	local result = vim.system(cmd, { text = true }):wait()
	assert(result.code == 0, result.stderr)
	return vim.trim(result.stdout)
end

local function fixture()
	local dir = vim.fn.tempname()
	vim.fn.mkdir(dir, "p")
	command(dir, { "init", "-q" })
	command(dir, { "config", "user.email", "test@example.test" })
	command(dir, { "config", "user.name", "Test" })
	return dir
end

local function put(dir, path, text)
	vim.fn.mkdir(vim.fs.dirname(dir .. "/" .. path), "p")
	local file = assert(io.open(dir .. "/" .. path, "wb"))
	file:write(text)
	file:close()
end

local function commit(dir)
	command(dir, { "add", "." })
	command(dir, { "commit", "-qm", "fixture" })
	return command(dir, { "rev-parse", "HEAD" })
end

local function set_fixture_revision(dir, sha)
	command(dir, { "read-tree", "-u", "-m", "HEAD", sha })
	command(dir, { "update-ref", "--no-deref", "HEAD", sha })
end

local function load_files(session)
	for _, file in ipairs(session.files) do
		require("review.session").load_file(file)
	end
	return session
end

local function loaded_build(...)
	return load_files(require("review.session").build(...))
end

return function(t)
	t.test("backend empty tree failures preserve Git diagnostics without Lua locations", function()
		local git = require("review.git")
		local output = git.output
		local message = "fatal: cannot read /tmp/legitimate.lua:42: object"
		git.output = function()
			return nil, message
		end
		local ok, err = pcall(git.empty_tree, "/unused")
		git.output = output
		t.eq(ok, false)
		t.eq(err, message)
	end)
	t.test("backend repository warnings do not expose Lua source locations", function()
		local root = fixture()
		put(root, "file", "old")
		commit(root)
		local ref = command(root, { "symbolic-ref", "HEAD" })
		put(root, ".git/" .. ref, string.rep("1", 40) .. "\n")
		local s = require("review.session").build(root)
		t.eq(#s.warnings, 1)
		t.ok(s.warnings[1]:find("^%.: Repository unavailable: Cannot resolve repository HEAD:"), s.warnings[1])
		t.eq(s.warnings[1]:find("review/session.lua", 1, true), nil)
	end)
	t.test("backend invalid diff records have location-free warnings", function()
		local root = fixture()
		put(root, "file", "old")
		commit(root)
		local git = require("review.git")
		local output = git.output
		git.output = function(dir, args)
			if args[1] == "diff" then
				return "malformed\0"
			end
			return output(dir, args)
		end
		local ok, s = pcall(require("review.session").build, root)
		git.output = output
		t.ok(ok, s)
		t.eq(s.warnings[1], ".: Repository unavailable: Invalid Git raw diff record: malformed")
	end)
	t.test("backend lazy blob failures retain only the Git error message", function()
		local root = fixture()
		put(root, "file", "old")
		commit(root)
		put(root, "file", "new")
		local session, git = require("review.session"), require("review.git")
		local s = session.build(root)
		local output = git.output
		local message = "fatal: unavailable /tmp/source.lua:19: blob"
		git.output = function(dir, args)
			if args[1] == "show" then
				return nil, message
			end
			return output(dir, args)
		end
		local ok, file = pcall(session.load_file, s.files[1])
		git.output = output
		t.ok(ok, file)
		t.eq(file.kind, "unavailable")
		t.eq(file.message, message)
	end)
	t.test("backend nested parallel groups yield without reentrant waits", function()
		local root = fixture()
		put(root, "file", "old")
		local head = commit(root)
		local git = require("review.git")
		local wait = vim.wait
		vim.wait = function(...)
			assert(coroutine.running() == nil, "nested group must yield instead of waiting inside its parent")
			return wait(...)
		end
		local ok, result = pcall(git.parallel, {
			function()
				local empty = git.parallel {}
				assert(#empty == 0)
				return git.parallel {
					function()
						return git.resolve(root, "HEAD")
					end,
					function()
						return git.parallel {
							function()
								return git.resolve(root, "HEAD")
							end,
							function()
								error("isolated failure", 0)
							end,
						}
					end,
				}
			end,
			function()
				return git.resolve(root, "HEAD")
			end,
		})
		vim.wait = wait
		t.ok(ok, result)
		t.ok(result[1].ok, result[1].value)
		t.eq(result[1].value[1].value, head)
		t.ok(result[1].value[2].ok)
		t.eq(result[1].value[2].value[1].value, head)
		t.eq(result[1].value[2].value[2], { ok = false, value = "isolated failure" })
		t.eq(result[2], { ok = true, value = head })
	end)
	t.test("backend sibling and nested submodules execute concurrently with isolated failures", function()
		local leaf = fixture()
		put(leaf, "file", "leaf old")
		commit(leaf)
		local branch = fixture()
		put(branch, "file", "branch old")
		for _, name in ipairs { "nestedgood", "nestedbad" } do
			command(branch, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", leaf, name })
		end
		commit(branch)
		local root = fixture()
		put(root, "rootfile", "root old")
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", branch, "parent" })
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", leaf, "sibling" })
		local head = commit(root)
		command(root, { "-c", "protocol.file.allow=always", "submodule", "update", "--init", "--recursive", "-q" })
		put(root, "rootfile", "root changed")
		put(root .. "/parent", "file", "branch changed")
		put(root .. "/sibling", "file", "sibling changed")
		put(root .. "/parent/nestedgood", "file", "nested changed")
		put(root .. "/parent/nestedbad", ".git", "gitdir: /missing-review-nested-object-dir\n")
		local index = command(root, { "ls-files", "--stage", "-z" })
		local git, active, peak = require("review.git"), { 0, 0 }, { 0, 0 }
		local run = git.run
		git.run = function(dir, args, callback)
			local group = (dir == root .. "/parent" or dir == root .. "/sibling") and 1
				or ((dir == root .. "/parent/nestedgood" or dir == root .. "/parent/nestedbad") and 2)
			if callback and group then
				active[group] = active[group] + 1
				peak[group] = math.max(peak[group], active[group])
				local done = callback
				callback = function(result)
					active[group] = active[group] - 1
					done(result)
				end
			end
			return run(dir, args, callback)
		end
		local ok, s = pcall(function()
			local discovery = require("review.discovery")
			local found = discovery.discover(root)
			t.eq(#found.repos, 5)
			t.ok(peak[1] >= 2, "discovery sibling Git jobs must overlap")
			t.ok(peak[2] >= 2, "discovery nested sibling Git jobs must overlap")
			t.eq(active, { 0, 0 })
			peak = { 0, 0 }
			local discover = discovery.discover
			discovery.discover = function()
				return found
			end
			local built, session = pcall(require("review.session").build, root)
			discovery.discover = discover
			t.ok(built, session)
			return session
		end)
		git.run = run
		t.ok(ok, s)
		t.ok(peak[1] >= 2, "sibling submodule Git jobs must overlap")
		t.ok(peak[2] >= 2, "nested sibling submodule Git jobs must overlap")
		t.eq(active, { 0, 0 })
		local by = {}
		for _, file in ipairs(s.files) do
			by[file.root_path] = file
		end
		for _, path in ipairs { "rootfile", "parent/file", "sibling/file", "parent/nestedgood/file" } do
			t.ok(by[path], path .. " must remain available after nested failure")
			t.eq(by[path].base_content, nil)
		end
		t.eq(by["parent/nestedbad/[unavailable]"].kind, "unavailable")
		t.ok(#s.warnings > 0)
		t.eq(command(root, { "rev-parse", "HEAD" }), head)
		t.eq(command(root, { "ls-files", "--stage", "-z" }), index)
		t.eq(require("review.session").load_file(by.rootfile).target_content, "root changed")
		t.eq(require("review.session").load_file(by["parent/nestedgood/file"]).target_content, "nested changed")
	end)
	t.test("backend malformed child metadata cannot hide parent worktree changes", function()
		local child = fixture()
		put(child, "file", "old")
		commit(child)
		local root = fixture()
		put(root, "rootfile", "old")
		for _, name in ipairs { "bad", "good", "removed" } do
			command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, name })
		end
		commit(root)
		put(root, "rootfile", "new")
		put(root .. "/good", "file", "new")
		command(root, { "update-index", "--force-remove", "removed" })
		put(root .. "/bad", ".git", "gitdir: /missing-review-fixture-object-dir\n")
		local s = require("review.session").build(root)
		local by = {}
		for _, file in ipairs(s.files) do
			by[file.root_path] = file
		end
		t.ok(by.rootfile, "parent modified file must survive bad child")
		t.ok(by["good/file"], "healthy child must remain reviewable")
		t.ok(by["bad/[unavailable]"], "broken child must remain commentable")
		t.ok(by.good and by.good.kind == "submodule", "healthy gitlink summary must remain commentable")
		t.ok(by.bad and by.bad.kind == "submodule", "broken gitlink summary must remain commentable")
		t.eq(by.removed.target_content, "")
	end)
	t.test("backend failed git diff remains commentable and siblings continue", function()
		local workspace = vim.fn.tempname()
		vim.fn.mkdir(workspace, "p")
		for _, name in ipairs { "bad", "good" } do
			vim.fn.mkdir(workspace .. "/" .. name, "p")
			command(workspace .. "/" .. name, { "init", "-q" })
			put(workspace .. "/" .. name, "file", "old")
			commit(workspace .. "/" .. name)
			put(workspace .. "/" .. name, "file", "new")
		end
		local git = require("review.git")
		local run = git.run
		git.run = function(dir, args, callback)
			if dir == workspace .. "/bad" and args[1] == "diff" then
				local result = { code = 128, stdout = "", stderr = "broken diff object" }
				if callback then
					callback(result)
				end
				return result
			end
			return run(dir, args, callback)
		end
		local ok, s = pcall(require("review.session").build, workspace)
		git.run = run
		t.ok(ok, s)
		local by = {}
		for _, file in ipairs(s.files) do
			by[file.repo] = file
		end
		t.ok(by.bad)
		t.eq(by.bad.kind, "unavailable")
		t.eq(by.good.path, "file")
		t.ok(#s.warnings > 0)
	end)
	t.test("backend corrupt HEAD cannot masquerade as an unborn repository", function()
		local root = fixture()
		put(root, "file", "committed")
		commit(root)
		local ref = command(root, { "symbolic-ref", "HEAD" })
		put(root, ".git/" .. ref, string.rep("1", 40) .. "\n")
		local s = require("review.session").build(root)
		t.eq(#s.repos, 1)
		t.eq(#s.files, 1)
		t.eq(s.files[1].kind, "unavailable")
		t.ok(#s.warnings > 0)
	end)
	t.test("backend normal HEAD and objects paths are not a git directory", function()
		local root = fixture()
		put(root, "HEAD", "project file")
		put(root, "objects/file", "project objects")
		commit(root)
		put(root, "HEAD", "changed")
		local s = require("review.session").build(root)
		t.eq(#s.files, 1)
		t.eq(s.files[1].kind, "file")
		t.eq(s.files[1].path, "HEAD")
	end)
	t.test("backend removed initialized module survives broken worktree config", function()
		local child = fixture()
		put(child, "file", "child")
		commit(child)
		local root = fixture()
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "sub" })
		local base = commit(root)
		command(root, { "rm", "-q", "-f", "sub" })
		local target = commit(root)
		local s = loaded_build(root, base .. ".." .. target)
		local found
		for _, f in ipairs(s.files) do
			if f.root_path == "sub/file" then
				found = f
			end
		end
		t.ok(found, "removed module content should remain available")
		t.eq(found.base_content, "child")
	end)
	t.test("backend skips unchanged uninitialized modules", function()
		local child = fixture()
		put(child, "file", "child")
		commit(child)
		local root = fixture()
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "sub" })
		commit(root)
		command(root, { "submodule", "deinit", "-f", "--all" })
		local s = loaded_build(root)
		t.eq(#s.files, 0)
		t.eq(#s.warnings, 0)
	end)
	t.test("backend honors explicitly supplied skipped workspace root", function()
		local workspace = vim.fn.tempname() .. "/node_modules"
		vim.fn.mkdir(workspace .. "/repo", "p")
		command(workspace .. "/repo", { "init", "-q" })
		local found = require("review.discovery").discover(workspace, { skip = { "node_modules" } })
		t.eq(#found.repos, 1)
	end)
	t.test("backend canonical order groups repository before file path", function()
		local root = fixture()
		put(root, "z", "old")
		commit(root)
		put(root, "z", "new")
		vim.fn.mkdir(root .. "/a", "p")
		command(root .. "/a", { "init", "-q" })
		put(root .. "/a", "file", "old")
		commit(root .. "/a")
		put(root .. "/a", "file", "new")
		local s = loaded_build(root)
		t.eq(s.files[1].root_path, "z")
		t.eq(s.files[2].root_path, "a/file")
	end)
	t.test("backend lazy blobs and concurrent independent repositories", function()
		local root = vim.fn.tempname()
		vim.fn.mkdir(root, "p")
		for _, name in ipairs { "a", "b" } do
			local dir = root .. "/" .. name
			vim.fn.mkdir(dir, "p")
			command(dir, { "init", "-q" })
			for i = 1, 12 do
				put(dir, "file" .. i, "old")
			end
			commit(dir)
			for i = 1, 12 do
				put(dir, "file" .. i, "new")
			end
		end
		local git = require("review.git")
		local original = git.run
		local blobs, active, peak = 0, 0, 0
		git.run = function(dir, args, callback)
			if args[1] == "show" then
				blobs = blobs + 1
			end
			if callback then
				active = active + 1
				peak = math.max(peak, active)
				local done = callback
				callback = function(result)
					active = active - 1
					done(result)
				end
			end
			return original(dir, args, callback)
		end
		local session = require("review.session")
		local ok, err = pcall(function()
			local s = session.build(root)
			t.eq(#s.files, 24)
			t.eq(blobs, 0)
			t.ok(peak >= 2, "independent repos must actually have concurrent git processes")
			for _, f in ipairs(s.files) do
				t.eq(f.base_content, nil)
				t.eq(session.is_reviewed(s, f), false)
			end
			t.eq(blobs, 0)
			local f = s.files[1]
			t.eq(session.load_file(f), f)
			t.eq(f.base_content, "old")
			t.eq(f.target_content, "new")
			t.eq(blobs, 1)
			s.ui = { token = true }
			session.refresh(s)
			t.eq(s.ui.token, true)
			session.load_file(s.files[1])
			t.eq(blobs, 1, "unchanged base blobs survive refresh")
		end)
		git.run = original
		t.ok(ok, err)
	end)
	t.test("backend refresh preserves selected file identity after sorting", function()
		local root = fixture()
		put(root, "z", "old")
		commit(root)
		put(root, "z", "new")
		local session = require("review.session")
		local s = session.build(root)
		s.ui = { index = 1, token = true }
		put(root, "a", "added")
		session.refresh(s)
		t.eq(s.ui.token, true)
		t.eq(s.files[s.ui.index].path, "z")
	end)
	t.test("backend isolates a failing submodule and continues its siblings", function()
		local child = fixture()
		put(child, "file", "child")
		commit(child)
		local root = fixture()
		put(root, "root", "root")
		local base = commit(root)
		for _, name in ipairs { "first", "second" } do
			command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, name })
		end
		local target = commit(root)
		local git = require("review.git")
		local empty, failed = git.empty_tree, false
		git.empty_tree = function(dir)
			if not failed then
				failed = true
				error("broken module fixture")
			end
			return empty(dir)
		end
		local ok, s = pcall(require("review.session").build, root, base .. ".." .. target)
		git.empty_tree = empty
		t.ok(ok, s)
		local children, unavailable = 0, 0
		for _, file in ipairs(s.files) do
			if file.path == "file" then
				children = children + 1
			end
			if file.kind == "unavailable" then
				unavailable = unavailable + 1
			end
		end
		t.eq(children, 1)
		t.eq(unavailable, 1)
		t.ok(#s.warnings > 0)
	end)
	t.test("backend uninitialized gitlink uses index SHA instead of parent HEAD", function()
		local child = fixture()
		put(child, "file", "old")
		local old = commit(child)
		put(child, "file", "new")
		local new = commit(child)
		local root = fixture()
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "child" })
		set_fixture_revision(root .. "/child", old)
		commit(root)
		command(root, { "submodule", "deinit", "-f", "--all" })
		command(root, { "update-index", "--cacheinfo", "160000," .. new .. ",child" })
		local s = loaded_build(root)
		local found
		for _, f in ipairs(s.files) do
			if f.kind == "submodule" then
				found = f
			end
		end
		t.ok(found)
		t.eq(found.target_content, "Subproject commit " .. new .. "\n")
	end)
	t.test("backend supports ranges untracked binary renames modes and unborn repos", function()
		local dir = fixture()
		put(dir, "old name", "one\n")
		put(dir, "mode", "mode\n")
		local a = commit(dir)
		command(dir, { "mv", "old name", "new name" })
		put(dir, "binary", "a\0b")
		local b = commit(dir)
		put(dir, "untracked", "live")
		local session = require("review.session")
		local s = loaded_build(dir, a .. ".." .. b)
		t.eq(#s.files, 2)
		t.eq(s.repos[1].target, b)
		local by = {}
		for _, f in ipairs(s.files) do
			by[f.path] = f
		end
		t.eq(by["new name"].old_path, "old name")
		t.eq(by.binary.binary, true)
		t.eq(by.binary.target_content, "a\0b")
		s = loaded_build(dir, b)
		t.eq(#s.files, 1)
		t.eq(s.files[1].path, "untracked")
		t.eq(s.files[1].status, "A")
		local empty = fixture()
		put(empty, "fresh", "fresh")
		s = loaded_build(empty)
		t.eq(#s.files, 1)
		t.eq(s.files[1].base_content, "")
		s = loaded_build(dir, "nonexistent-ref")
		t.eq(#s.repos, 0)
		t.ok(#s.warnings > 0)
		vim.uv.fs_chmod(dir .. "/mode", 493)
		s = loaded_build(dir)
		by = {}
		for _, f in ipairs(s.files) do
			by[f.path] = f
		end
		t.eq(by.mode.base_mode, "100644")
		t.eq(by.mode.target_mode, "100755")
		session.toggle_reviewed(s, by.mode)
		vim.uv.fs_chmod(dir .. "/mode", 420)
		t.ok(not session.is_reviewed(s, by.mode))
	end)

	t.test("backend discovers workspace nested repositories and bounded depth", function()
		local root = vim.fn.tempname()
		vim.fn.mkdir(root, "p")
		local first = root .. "/one"
		vim.fn.mkdir(first, "p")
		command(first, { "init", "-q" })
		put(first, "file", "first")
		commit(first)
		put(first, "file", "changed")
		local second = first .. "/nested"
		vim.fn.mkdir(second, "p")
		command(second, { "init", "-q" })
		put(second, "file", "second")
		commit(second)
		put(second, "file", "changed")
		local discovery = require("review.discovery")
		local found = discovery.discover(root, { max_depth = 3 })
		t.eq(#found.repos, 2)
		local s = loaded_build(root)
		t.eq(#s.files, 2)
		t.eq(s.files[2].root_path, "one/nested/file")
		t.eq(#discovery.discover(root, { max_depth = 0 }).repos, 0)
		t.eq(#discovery.discover(root, { skip = { "one" } }).repos, 0)
	end)
	t.test("backend propagates recursive submodule gitlinks and handles removed or unavailable modules", function()
		local child = fixture()
		put(child, "inside", "old\n")
		local old = commit(child)
		put(child, "inside", "new\n")
		local new = commit(child)
		local root = fixture()
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "modules/child" })
		set_fixture_revision(root .. "/modules/child", old)
		local a = commit(root)
		set_fixture_revision(root .. "/modules/child", new)
		local b = commit(root)
		local session = require("review.session")
		local s = loaded_build(root, a .. ".." .. b)
		t.eq(#s.repos, 2)
		t.eq(s.repos[2].base, old)
		t.eq(s.repos[2].target, new)
		local by = {}
		for _, f in ipairs(s.files) do
			by[f.root_path] = f
		end
		t.eq(by["modules/child"].kind, "submodule")
		t.eq(by["modules/child/inside"].base_content, "old\n")
		t.eq(by["modules/child/inside"].target_content, "new\n")
		put(root .. "/modules/child", "inside", "dirty\n")
		s = loaded_build(root .. "/modules/child")
		t.eq(s.root, root)
		by = {}
		for _, f in ipairs(s.files) do
			by[f.root_path] = f
		end
		t.eq(by["modules/child/inside"].base_content, "new\n")
		t.eq(by["modules/child/inside"].target_content, "dirty\n")
		command(root, { "submodule", "deinit", "-f", "--all" })
		s = loaded_build(root)
		local unavailable = false
		for _, f in ipairs(s.files) do
			unavailable = unavailable or f.kind == "unavailable"
		end
		t.eq(unavailable, false, "unchanged uninitialized module is intentionally skipped")
		command(root, { "rm", "-q", "-f", "modules/child" })
		local removed = commit(root)
		s = loaded_build(root, b .. ".." .. removed)
		by = {}
		for _, f in ipairs(s.files) do
			by[f.root_path] = f
		end
		t.eq(by["modules/child/inside"].status, "D")
		t.eq(by["modules/child/inside"].base_content, "new\n")
		t.eq(by["modules/child/inside"].target_content, "")
	end)

	t.test("backend handles binary review hashes live buffers unusual paths and deleted files", function()
		local root = fixture()
		local name = "unicode-雪\tline\nname"
		put(root, name, "no newline")
		put(root, "deleted", "gone\n")
		commit(root)
		put(root, name, "changed")
		command(root, { "rm", "-q", "deleted" })
		put(root, "binary", string.char(255, 0, 254))
		local session = require("review.session")
		local s = loaded_build(root)
		local by = {}
		for _, f in ipairs(s.files) do
			by[f.path] = f
		end
		t.eq(by[name].target_content, "changed")
		t.eq(by.deleted.target_content, "")
		t.eq(by.deleted.status, "D")
		t.ok(session.hash(by.binary))
		session.toggle_reviewed(s, by[name])
		local buf = vim.fn.bufadd(root .. "/" .. name)
		vim.fn.bufload(buf)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "buffer edit" })
		t.ok(not session.is_reviewed(s, by[name]))
		s = load_files(session.refresh(s))
		by = {}
		for _, f in ipairs(s.files) do
			by[f.path] = f
		end
		t.eq(by[name].target_content, "buffer edit")
		vim.api.nvim_buf_delete(buf, { force = true })
	end)

	t.test("backend recurses nested modules and reports missing base objects", function()
		local leaf = fixture()
		put(leaf, "leaf", "old")
		local old = commit(leaf)
		put(leaf, "leaf", "new")
		local new = commit(leaf)
		local child = fixture()
		command(child, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", leaf, "leaf-module" })
		commit(child)
		local root = fixture()
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "child-module" })
		commit(root)
		command(root, { "-c", "protocol.file.allow=always", "submodule", "update", "--init", "--recursive" })
		put(root .. "/child-module/leaf-module", "leaf", "dirty")
		local session = require("review.session")
		local s = loaded_build(root .. "/child-module/leaf-module")
		t.eq(s.root, root)
		t.eq(#s.repos, 3)
		local by = {}
		for _, f in ipairs(s.files) do
			by[f.root_path] = f
		end
		t.eq(by["child-module/leaf-module/leaf"].base_content, "new")
		t.eq(by["child-module/leaf-module/leaf"].target_content, "dirty")
		command(root, { "update-index", "--cacheinfo", "160000," .. string.rep("1", 40) .. ",child-module" })
		command(root, { "commit", "-qm", "missing base" })
		s = loaded_build(root)
		local missing = false
		for _, f in ipairs(s.files) do
			missing = missing or (f.kind == "unavailable" and f.message:find("Base object") ~= nil)
		end
		t.ok(missing, "missing gitlink object should be unavailable")
	end)

	t.test("backend gitlink review hash follows live revision", function()
		local child = fixture()
		put(child, "file", "old")
		local old = commit(child)
		put(child, "file", "new")
		local new = commit(child)
		local root = fixture()
		command(root, { "-c", "protocol.file.allow=always", "submodule", "add", "-q", child, "child" })
		set_fixture_revision(root .. "/child", old)
		commit(root)
		set_fixture_revision(root .. "/child", new)
		local session = require("review.session")
		local s = loaded_build(root)
		local f
		for _, candidate in ipairs(s.files) do
			if candidate.kind == "submodule" then
				f = candidate
			end
		end
		t.ok(f)
		session.toggle_reviewed(s, f)
		set_fixture_revision(root .. "/child", old)
		t.ok(not session.is_reviewed(s, f), "gitlink revision change must invalidate review")
	end)

	t.test("backend reads added deinitialized custom named submodule objects", function()
		local child = fixture()
		put(child, "inside", "added")
		commit(child)
		local root = fixture()
		put(root, "root", "root")
		local base = commit(root)
		command(
			root,
			{ "-c", "protocol.file.allow=always", "submodule", "add", "-q", "--name", "custom", child, "modules/child" }
		)
		local target = commit(root)
		command(root, { "submodule", "deinit", "-f", "--all" })
		local s = loaded_build(root, base .. ".." .. target)
		local by = {}
		for _, f in ipairs(s.files) do
			by[f.root_path] = f
		end
		t.ok(by["modules/child/inside"], "added module must use target .gitmodules name")
		t.eq(by["modules/child/inside"].status, "A")
		t.eq(by["modules/child/inside"].target_content, "added")
	end)

	t.test("backend preserves zero byte loaded files", function()
		local root = fixture()
		put(root, "file", "old")
		commit(root)
		put(root, "file", "")
		local buf = vim.fn.bufadd(root .. "/file")
		vim.fn.bufload(buf)
		local s = loaded_build(root)
		t.eq(s.files[1].target_content, "")
		vim.api.nvim_buf_delete(buf, { force = true })
	end)

	t.test("backend coalesces staged deletion followed by untracked recreation", function()
		local root = fixture()
		put(root, "file", "old")
		commit(root)
		command(root, { "rm", "-q", "file" })
		put(root, "file", "new")
		local session = require("review.session")
		local s = loaded_build(root)
		t.eq(#s.files, 1)
		t.eq(s.files[1].status, "M")
		t.eq(s.files[1].base_content, "old")
		t.eq(s.files[1].target_content, "new")
		put(root, "file", "old")
		t.eq(#loaded_build(root).files, 0)
	end)

	t.test("backend preserves CRLF and binary bytes from loaded buffers", function()
		local root = fixture()
		put(root, "dos", "old\r\n")
		commit(root)
		put(root, "dos", "new\r\n")
		put(root, "nul", "x\0y\n")
		local session = require("review.session")
		local before = loaded_build(root)
		local buffers = {}
		for _, f in ipairs(before.files) do
			local buf = vim.fn.bufadd(root .. "/" .. f.path)
			vim.fn.bufload(buf)
			buffers[#buffers + 1] = buf
		end
		local after = loaded_build(root)
		for i, f in ipairs(after.files) do
			t.eq(f.target_content, before.files[i].target_content)
			t.eq(f.binary, before.files[i].binary)
		end
		for _, buf in ipairs(buffers) do
			vim.api.nvim_buf_delete(buf, { force = true })
		end
	end)

	t.test("backend supports triple dot and async argv safe git execution", function()
		local root = fixture()
		put(root, "file", "ancestor")
		local ancestor = commit(root)
		put(root, "file", "main")
		local main = commit(root)
		local tree = command(root, { "rev-parse", ancestor .. "^{tree}" })
		local side = command(root, { "commit-tree", tree, "-p", ancestor, "-m", "side" })
		local s = loaded_build(root, side .. "..." .. main)
		t.eq(s.repos[1].base, ancestor)
		t.eq(s.repos[1].target, main)
		t.eq(s.files[1].base_content, "ancestor")
		local result
		require("review.git").run(root, { "rev-parse", "HEAD" }, function(value)
			result = value
		end)
		t.ok(vim.wait(3000, function()
			return result ~= nil
		end))
		t.eq(result.code, 0)
		t.eq(vim.trim(result.stdout), main)
	end)

	t.test("backend loads HEAD against worktree and invalidates reviewed content", function()
		local dir = fixture()
		put(dir, "a.txt", "before\n")
		local head = commit(dir)
		put(dir, "a.txt", "after\n")
		local session = require("review.session")
		local s = loaded_build(dir)
		t.eq(s.root, dir)
		t.eq(#s.repos, 1)
		t.eq(s.repos[1].base, head)
		t.eq(#s.files, 1)
		local f = s.files[1]
		t.eq(f.root_path, "a.txt")
		t.eq(f.base_content, "before\n")
		t.eq(f.target_content, "after\n")
		t.eq(f.kind, "file")
		t.ok(not session.is_reviewed(s, f))
		session.toggle_reviewed(s, f)
		t.ok(session.is_reviewed(s, f))
		put(dir, "a.txt", "newer\n")
		t.ok(not session.is_reviewed(s, f))
	end)
end
