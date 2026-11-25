return function(t)
	local function sample()
		return {
			root = t.fixture(),
			repos = { { path = ".", base = "abc", target = "worktree" } },
			files = {},
			comments = {},
			reviewed = {},
		}
	end
	t.test("stale worktree comments keep tracking through redraw and write", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree", kind = "file" }
		local buf = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_buf_set_name(buf, s.root .. "/a")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four", "five" })
		local comments = require("review.comments")
		local c = comments.add(s, f, { line = 3, body = "Fix this", buf = buf })
		vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "changed" })
		comments.add(s, f, { line = 5, body = "Other note", buf = buf })
		local before = c.line
		vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "prefix one", "prefix two" })
		vim.api.nvim_buf_call(buf, function()
			vim.cmd("silent write")
		end)
		t.eq(c.line, before + 2)
		local restored = vim.deepcopy(s)
		require("review.store").load(restored)
		t.eq(restored.comments[1].line, before + 2)
		t.eq(require("review.export").snapshot(s).comments[1].stale, true)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("file comments remain fresh through edits but detect missing files", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree", kind = "file" }
		vim.fn.writefile({ "before" }, s.root .. "/a")
		local c = require("review.comments").add(s, f, { line = 0, body = "Whole file" })
		vim.fn.writefile({ "entirely", "different" }, s.root .. "/a")
		t.eq(require("review.export").snapshot(s).comments[1].stale, false)
		t.eq(c.anchor_hash, nil)
		assert(vim.uv.fs_unlink(s.root .. "/a"))
		t.eq(require("review.export").snapshot(s).comments[1].stale, true)
	end)
	t.test("file notes distinguish deleted loaded files from unsaved files", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		vim.fn.writefile({ "existing" }, s.root .. "/a")
		local buf = vim.fn.bufadd(s.root .. "/a")
		vim.fn.bufload(buf)
		require("review.comments").add(s, f, { line = 0, body = "File", buf = buf })
		assert(vim.uv.fs_unlink(s.root .. "/a"))
		t.eq(require("review.export").snapshot(s).comments[1].stale, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved replacement" })
		t.eq(require("review.export").snapshot(s).comments[1].stale, false)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("context omits only the synthetic final newline element", function()
		require("review.config").setup { export = { context = 10 } }
		for _, case in ipairs {
			{ "one\ntwo\n", { "one", "two" } },
			{ "one\n\n", { "one", "" } },
			{ "one\ntwo", { "one", "two" } },
		} do
			local s = sample()
			local f =
				{ repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree", base_content = case[1] }
			s.files = { f }
			require("review.comments").add(s, f, { side = "old", line = 1, body = "Context" })
			t.eq(require("review.export").snapshot(s).comments[1].context.lines, case[2])
		end
	end)
	t.test("user validation and storage diagnostics omit Lua source locations", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree", kind = "file" }
		local ok, err = pcall(require("review.comments").add, s, f, { line = 0, body = "" })
		t.eq(ok, false)
		t.eq(err, "Empty comment")
		ok, err = pcall(require("review.export").generate, s, "missing")
		t.eq(ok, false)
		t.eq(err, "Unknown review format: missing")
		local store = require("review.store")
		store.save(s)
		for _, invalid in ipairs { "invalid json", "null", "42", "true", '"not a store"' } do
			vim.fn.writefile({ invalid }, store.path(s.root))
			ok, err = pcall(store.load, s)
			t.eq(ok, false)
			t.eq(err, "Invalid review store: " .. store.path(s.root))
		end
	end)
	t.test("unchanged annotation attach sync and export do not rewrite storage", function()
		local s = sample()
		local file = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "first", "second" })
		local comments, store = require("review.comments"), require("review.store")
		comments.add(s, file, { line = 2, body = "Here", buf = buf })
		local save, writes = store.save, 0
		store.save = function(...)
			writes = writes + 1
			return save(...)
		end
		local ok, err = pcall(function()
			comments.attach(s, buf, file, "new")
			comments.sync(s, buf)
			require("review.export").snapshot(s)
			t.eq(writes, 0)
			vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "prefix" })
			comments.sync(s, buf)
			t.eq(writes, 1)
			comments.sync(s, buf)
			t.eq(writes, 1)
		end)
		store.save = save
		vim.api.nvim_buf_delete(buf, { force = true })
		t.ok(ok, err)
	end)
	t.test("no-op comment mutations do not write storage", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		local comments, store = require("review.comments"), require("review.store")
		local c = comments.add(s, f, { line = 0, body = "Same" })
		local save, writes = store.save, 0
		store.save = function(...)
			writes = writes + 1
			return save(...)
		end
		local ok, err = pcall(function()
			comments.update(s, c.id, { body = "Same", type = "note" })
			comments.delete(s, "missing")
			t.eq(writes, 0)
			comments.update(s, c.id, { body = "Changed" })
			t.eq(writes, 1)
		end)
		store.save = save
		t.ok(ok, err)
	end)
	t.test("export resolves bracket filenames by exact buffer name", function()
		require("review.config").setup()
		local s = sample()
		local file = { repo = ".", path = "foo[1].lua", root_path = "foo[1].lua", base = "abc", target = "worktree" }
		vim.fn.writefile({ "disk" }, s.root .. "/foo[1].lua")
		local wrong = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_buf_set_name(wrong, s.root .. "/foo1.lua")
		vim.api.nvim_buf_set_lines(wrong, 0, -1, false, { "wrong file" })
		local buf = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_buf_set_name(buf, s.root .. "/foo[1].lua")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved exact file" })
		require("review.comments").add(s, file, { line = 1, body = "Exact", buf = buf })
		local c = require("review.export").snapshot(s).comments[1]
		t.eq(c.context.lines[1], "unsaved exact file")
		vim.api.nvim_buf_delete(buf, { force = true })
		vim.api.nvim_buf_delete(wrong, { force = true })
	end)
	t.test("detaching one buffer removes only its annotation tracker", function()
		local s = sample()
		local comments = require("review.comments")
		local first, second = vim.api.nvim_create_buf(false, true), vim.api.nvim_create_buf(false, true)
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		comments.attach(s, first, f, "old")
		comments.attach(s, second, f, "new")
		comments.detach_buffer(s, first)
		t.eq(comments.attached[first], nil)
		t.ok(comments.attached[second])
		vim.api.nvim_buf_delete(first, { force = true })
		vim.api.nvim_buf_delete(second, { force = true })
	end)
	t.test("worktree notes in revision reviews are stale only after anchor changes", function()
		require("review.config").setup()
		local s = sample()
		s.repos[1].target = "revision-b"
		local f = { repo = ".", path = "a.lua", root_path = "a.lua", base = "abc", target = "worktree" }
		local buf = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_buf_set_name(buf, s.root .. "/a.lua")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "first", "anchored", "last" })
		local comments, export = require("review.comments"), require("review.export")
		local c = comments.add(s, f, { line = 2, body = "Worktree note", buf = buf })
		t.eq(export.snapshot(s).comments[1].stale, false)
		vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "prefix" })
		t.eq(export.snapshot(s).comments[1].stale, false)
		t.eq(c.line, 3)
		vim.api.nvim_buf_set_lines(buf, 2, 3, false, { "changed anchor" })
		t.eq(export.snapshot(s).comments[1].stale, true)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("revision changes with identical anchored code remain fresh", function()
		local s = sample()
		local f = {
			repo = ".",
			path = "a.lua",
			root_path = "a.lua",
			base = "abc",
			target = "worktree",
			base_content = "same\n",
		}
		s.files = { f }
		require("review.comments").add(s, f, { side = "old", line = 1, body = "Same code" })
		s.repos[1].base, f.base = "new-revision", "new-revision"
		t.eq(require("review.export").snapshot(s).comments[1].stale, false)
		f.base_content = "different\n"
		t.eq(require("review.export").snapshot(s).comments[1].stale, true)
	end)
	t.test("historical panes cannot move worktree note anchors", function()
		local s = sample()
		local work = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		local historical = vim.tbl_extend("force", work, { target = "revision-b" })
		local buf, oldbuf = vim.api.nvim_create_buf(true, false), vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_name(buf, s.root .. "/a")
		for _, b in ipairs { buf, oldbuf } do
			vim.api.nvim_buf_set_lines(b, 0, -1, false, { "first", "anchor", "last" })
		end
		local comments = require("review.comments")
		local c = comments.add(s, work, { line = 2, body = "Worktree", buf = buf })
		comments.attach(s, oldbuf, historical, "new")
		vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "prefix" })
		comments.sync(s, buf)
		comments.sync(s, oldbuf)
		t.eq(c.line, 3)
		t.eq(require("review.export").snapshot(s).comments[1].stale, false)
		comments.detach_buffer(s, oldbuf)
		t.eq(c.line, 3)
		vim.api.nvim_buf_delete(buf, { force = true })
		vim.api.nvim_buf_delete(oldbuf, { force = true })
	end)
	t.test("immutable file comments hash source bytes not scratch rendering", function()
		for _, spec in ipairs {
			{ text = "no final LF" },
			{ text = "a\0b", binary = true },
			{ text = "destination", mode = "120000" },
		} do
			local s = sample()
			s.repos[1].target = "revision"
			local f = {
				repo = ".",
				path = "a",
				root_path = "a",
				base = "abc",
				target = "revision",
				kind = "file",
				target_content = spec.text,
				base_content = "",
				binary = spec.binary,
				target_mode = spec.mode,
			}
			s.files = { f }
			local buf = vim.api.nvim_create_buf(false, true)
			vim.api.nvim_buf_set_lines(buf, 0, -1, false, { spec.binary and "Binary file" or spec.text })
			require("review.comments").add(s, f, { line = 0, body = "File note", buf = buf })
			t.eq(require("review.export").snapshot(s).comments[1].stale, false)
			vim.api.nvim_buf_delete(buf, { force = true })
		end
	end)
	t.test("outside binary notes without diff metadata remain file-only", function()
		local s = sample()
		local f =
			{ repo = ".", path = "binary", root_path = "binary", base = "abc", target = "worktree", kind = "file" }
		local buf = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_buf_set_name(buf, s.root .. "/binary")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a\0b" })
		local comments = require("review.comments")
		t.eq(pcall(comments.add, s, f, { line = 1, body = "Forbidden", buf = buf }), false)
		t.eq(#s.comments, 0)
		comments.add(s, f, { line = 0, body = "Allowed", buf = buf })
		t.eq(#s.comments, 1)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("anchor source uses explicit submodule object database locations", function()
		local s = sample()
		s.repos[1].dir, s.repos[1]._git_dir = s.root .. "/removed", s.root .. "/.git/modules/removed"
		local git, location = require("review.git"), nil
		local output = git.output
		git.output = function(dir)
			location = dir
			return "original\n"
		end
		local ok, text = pcall(
			require("review.anchor").text,
			s,
			{ repo = ".", path = "a", root_path = "a", side = "old", base = "abc" }
		)
		git.output = output
		t.ok(ok, text)
		t.eq(location, { git_dir = s.repos[1]._git_dir })
		t.eq(text, "original\n")
	end)
	t.test("worktree symlink anchors read link bytes despite loaded target buffer", function()
		local s = sample()
		vim.fn.writefile({ "target contents" }, s.root .. "/destination")
		assert(vim.uv.fs_symlink("destination", s.root .. "/link"))
		local buf = vim.fn.bufadd(s.root .. "/link")
		vim.fn.bufload(buf)
		t.eq(require("review.buffers").read(s.root .. "/link"), "destination")
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("comments persist edit delete and archive", function()
		local config = require("review.config")
		config.setup()
		local s = sample()
		local file =
			{ repo = ".", path = "a.lua", root_path = "a.lua", base = "abc", target = "worktree", kind = "file" }
		local comments = require("review.comments")
		local c = comments.add(s, file, { line = 2, end_line = 4, side = "old", body = "Fix", type = "issue" })
		t.eq(c.path, "a.lua")
		comments.update(s, c.id, { body = "Fixed", type = "note" })
		local restored = vim.deepcopy(s)
		restored.comments = {}
		require("review.store").load(restored)
		t.eq(restored.comments[1].body, "Fixed")
		comments.delete(s, c.id)
		t.eq(#s.comments, 0)
		comments.add(s, file, { line = 0, body = "File note" })
		local archive = require("review.store").archive(s)
		t.ok(vim.uv.fs_stat(archive))
		t.eq(#s.comments, 0)
	end)
	t.test("extmark tracking after edit and write", function()
		local s = sample()
		local file =
			{ repo = ".", path = "a.lua", root_path = "a.lua", base = "abc", target = "worktree", kind = "file" }
		local buf = vim.api.nvim_create_buf(true, false)
		vim.api.nvim_buf_set_name(buf, s.root .. "/a.lua")
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four" })
		local comments = require("review.comments")
		local c = comments.add(s, file, { line = 2, end_line = 3, body = "Tracked", buf = buf })
		vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "new" })
		vim.api.nvim_buf_call(buf, function()
			vim.cmd.write()
		end)
		t.eq(c.line, 3)
		t.eq(c.end_line, 4)
		local loaded = vim.deepcopy(s)
		loaded.comments = {}
		require("review.store").load(loaded)
		t.eq(loaded.comments[1].line, 3)
		t.eq(loaded.comments[1].end_line, 4)
		vim.api.nvim_buf_set_lines(buf, 2, 4, false, {})
		vim.api.nvim_buf_call(buf, function()
			vim.cmd.write()
		end)
		t.ok(c.line >= 1 and c.end_line >= c.line)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("stale annotations retain original coordinates and omit unrelated context", function()
		require("review.config").setup()
		local s = sample()
		local f = {
			repo = ".",
			path = "a.lua",
			root_path = "a.lua",
			base = "older",
			target = "worktree",
			base_content = "unrelated\n",
		}
		local c = require("review.comments").add(s, f, { side = "old", line = 100, body = "Old code" })
		f.base = "abc"
		s.files = { f }
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unrelated" })
		require("review.comments").attach(s, buf, f, "old")
		local snap = require("review.export").snapshot(s)
		t.eq(c.line, 100)
		t.eq(snap.comments[1].context, nil)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("archive retention and session root isolation", function()
		local s, other = sample(), sample()
		local store = require("review.store")
		t.ok(store.path(s.root) ~= store.path(other.root))
		local old = store.archive(s)
		assert(vim.uv.fs_utime(old, os.time() - 31 * 86400, os.time() - 31 * 86400))
		local recent = store.archive(s)
		t.eq(vim.uv.fs_stat(old), nil)
		t.ok(vim.uv.fs_stat(recent))
	end)
	t.test("atomic store retains previous data after short writes", function()
		local s = sample()
		local store = require("review.store")
		store.save(s)
		local original = table.concat(vim.fn.readfile(store.path(s.root)), "\n")
		local write = vim.uv.fs_write
		vim.uv.fs_write = function(fd, text, offset)
			return write(fd, text:sub(1, 1), offset)
		end
		local ok = pcall(store.save, s)
		vim.uv.fs_write = write
		t.eq(ok, false)
		t.eq(table.concat(vim.fn.readfile(store.path(s.root)), "\n"), original)
	end)
	t.test("comment hit testing follows unsaved edits", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		local buf = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "a", "b", "c" })
		local comments = require("review.comments")
		local c = comments.add(s, f, { line = 2, body = "Here", buf = buf })
		vim.api.nvim_buf_set_lines(buf, 0, 0, false, { "prefix" })
		t.eq(comments.at(s, f, "new", 3), c)
		t.eq(comments.at(s, f, "new", 2), nil)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("clipboard failure falls back and file comment side is exported", function()
		require("review.config").setup()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		require("review.comments").add(s, f, { line = 0, side = "old", body = "File note" })
		local has, setreg = vim.fn.has, vim.fn.setreg
		local registers = {}
		vim.fn.has = function()
			return 1
		end
		vim.fn.setreg = function(reg)
			table.insert(registers, reg)
			if reg == "+" then
				error("provider failed")
			end
		end
		local ok, text = pcall(require("review.export").deliver, s)
		vim.fn.has, vim.fn.setreg = has, setreg
		t.ok(ok, text)
		t.eq(registers, { "+", '"' })
		t.ok(text:find("a (old file)", 1, true))
	end)
	t.test("detaching a session prevents old buffers overwriting a replacement", function()
		local s = sample()
		local f = { repo = ".", path = "a", root_path = "a", base = "abc", target = "worktree" }
		local buf = vim.api.nvim_create_buf(false, true)
		local comments = require("review.comments")
		comments.add(s, f, { line = 1, body = "First", buf = buf })
		comments.detach(s)
		local next_session = vim.deepcopy(s)
		comments.add(next_session, f, { line = 1, body = "Second" })
		vim.api.nvim_exec_autocmds("BufWritePost", { buffer = buf })
		require("review.store").load(next_session)
		t.eq(#next_session.comments, 2)
		t.eq(comments.attached[buf], nil)
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("file only comments and stale snapshots", function()
		require("review.config").setup { export = { context = 0 } }
		local s = sample()
		local f =
			{ repo = ".", path = "binary", root_path = "binary", binary = true, base = "older", target = "worktree" }
		local comments = require("review.comments")
		t.eq(pcall(comments.add, s, f, { line = 1, body = "Not allowed" }), false)
		comments.add(s, f, { line = 0, body = "File comment" })
		local snapshot = require("review.export").snapshot(s)
		t.eq(snapshot.comments[1].stale, true)
		t.eq(snapshot.comments[1].context, nil)
		snapshot.comments[1].body = "Changed copy"
		t.eq(s.comments[1].body, "File comment")
		s.repos = {}
		t.eq(require("review.export").snapshot(s).comments[1].stale, true)
	end)
	t.test("export includes context for unchanged files outside diff", function()
		require("review.config").setup()
		local s = sample()
		local f = { repo = ".", path = "a.lua", root_path = "a.lua", base = "abc", target = "worktree" }
		vim.fn.writefile({ "first", "unchanged", "last" }, s.root .. "/a.lua")
		require("review.comments").add(s, f, { line = 2, body = "Unchanged note" })
		local c = require("review.export").snapshot(s).comments[1]
		t.ok(c.context)
		t.eq(c.context.lines[2], "unchanged")
	end)
	t.test("markdown json and custom formatter sinks", function()
		require("review.config").setup { export = { context = 1 } }
		local s = sample()
		local f = {
			repo = ".",
			path = "a.lua",
			root_path = "a.lua",
			base = "abc",
			target = "worktree",
			kind = "file",
			base_content = "one\ntwo\nthree\n",
			target_content = "new\n",
		}
		s.files = { f }
		require("review.comments").add(s, f, { side = "old", line = 2, body = "Fix", type = "issue" })
		local export = require("review.export")
		local md = export.generate(s, "markdown")
		t.ok(md:find("a.lua:~2", 1, true))
		t.ok(md:find("```lua\none\ntwo\nthree", 1, true))
		local json = vim.json.decode(export.generate(s, "json"))
		t.eq(json.version, 1)
		t.eq(json.comments[1].repo, ".")
		t.eq(json.comments[1].base, "abc")
		local received
		require("review.config").setup {
			export = {
				formats = {
					custom = function(r)
						return "root=" .. r.root
					end,
				},
				sinks = {
					function(text, format, r)
						received = { text, format, r.version }
					end,
				},
			},
		}
		export.deliver(s, "custom")
		t.eq(received, { "root=" .. s.root, "custom", 1 })
		require("review.config").setup()
	end)
end
