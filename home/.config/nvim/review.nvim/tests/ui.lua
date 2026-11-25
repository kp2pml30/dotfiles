return function(t)
	local function session()
		local root = t.fixture()
		vim.fn.writefile({ "new" }, root .. "/sample.txt")
		return {
			root = root,
			repos = {},
			comments = {},
			reviewed = {},
			warnings = {},
			files = {
				{
					repo = ".",
					path = "sample.txt",
					root_path = "sample.txt",
					status = "M",
					base_content = "old\n",
					target_content = "new\n",
					kind = "file",
					target = "worktree",
					_dir = root,
				},
			},
		}
	end
	t.test("ui edit mode preserves native replacement jump keys and reports active bindings", function()
		require("review.config").setup()
		local review, ui = require("review"), require("review.ui")
		local s = session()
		review.current = s
		ui.open(s)
		ui.toggle_readonly(s)
		for _, key in ipairs { "R", "<Tab>", "<S-Tab>", "<C-i>", "?" } do
			t.eq(vim.fn.maparg(key, "n"), "")
		end
		for _, key in ipairs {
			"]n",
			"[n",
			"]f",
			"[f",
			"<localleader>cR",
			"<localleader>c]",
			"<localleader>c[",
			"<localleader>c?",
		} do
			t.ok(type(vim.fn.maparg(key, "n", false, true).callback) == "function", "missing " .. key)
		end
		local notify, text = vim.notify, nil
		vim.notify = function(message)
			text = message
		end
		local ok, err = pcall(review.command, { fargs = { "help" } })
		vim.notify = notify
		t.ok(ok, err)
		t.ok(text and text:find("Edit Mode", 1, true))
		t.ok(text:find("<localleader>cR  toggle readonly", 1, true))
		t.ok(not text:find("\nR  toggle readonly", 1, true))
		t.ok(not text:find("<Tab>  next unreviewed", 1, true))
		t.ok(vim.tbl_contains(review.complete("he", "Review he"), "help"))
		vim.fn.maparg("<localleader>cR", "n", false, true).callback()
		t.eq(s.ui.readonly, true)
		vim.notify = function(message)
			text = message
		end
		review.help()
		vim.notify = notify
		t.ok(text:find("Readonly Mode", 1, true))
		t.ok(text:find("\nR  toggle readonly", 1, true))
		t.ok(text:find("<Tab>  next unreviewed", 1, true))
		t.ok(not text:find("<localleader>cR", 1, true))
		ui.close(s)
		review.current = nil
	end)
	t.test("ui rebind retains original modifiable scope until leaving", function()
		require("review.config").setup()
		local s = session()
		local ui = require("review.ui")
		ui.open(s)
		local buf, saved = s.ui.new_buf, s.ui.modifiable
		t.eq(saved[buf], true)
		vim.bo[buf].modifiable = true
		ui.bind(s)
		t.ok(s.ui.modifiable == saved, "rebinding must not recreate the original option scope")
		t.eq(saved[buf], true)
		ui.toggle_readonly(s)
		vim.bo[buf].modifiable = false
		ui.bind(s)
		t.ok(s.ui.modifiable == saved)
		ui.select(s, s.ui.index)
		t.ok(s.ui.modifiable == saved, "reselecting the same file must keep its original option scope")
		vim.api.nvim_set_current_tabpage(s.ui.previous)
		t.eq(vim.bo[buf].modifiable, true)
		vim.bo[buf].modifiable = false
		vim.api.nvim_set_current_tabpage(s.ui.tab)
		t.eq(s.ui.modifiable[buf], false)
		ui.toggle_readonly(s)
		ui.close(s)
		t.eq(vim.bo[buf].modifiable, false)
		vim.bo[buf].modifiable = true
	end)
	t.test("ui panel filetype triggers review FileType hooks", function()
		local seen
		local autocmd = vim.api.nvim_create_autocmd("FileType", {
			pattern = "review",
			callback = function(ev)
				seen = ev.buf
			end,
		})
		local s = session()
		require("review.ui").open(s)
		t.eq(vim.bo[s.ui.panel_buf].filetype, "review")
		t.eq(seen, s.ui.panel_buf)
		require("review.ui").close(s)
		vim.api.nvim_del_autocmd(autocmd)
	end)
	t.test("ui validation errors omit Lua source prefixes", function()
		local review = require("review")
		review.current = nil
		local ok, err = pcall(review.note)
		t.eq(ok, false)
		t.eq(err, "No active review; run :Review first")
		local s = session()
		review.current = s
		local buf = vim.api.nvim_create_buf(false, true)
		local called, message = pcall(review.context, buf)
		t.eq(called, false)
		t.eq(message, "Notes require a file buffer")
		vim.api.nvim_buf_delete(buf, { force = true })
		review.current = nil
	end)
	t.test("ui navigation releases old diff buffers and comment attachments", function()
		local s = session()
		for i = 2, 15 do
			local file = vim.deepcopy(s.files[1])
			file.path, file.root_path, file.target =
				string.format("f%02d.txt", i), string.format("f%02d.txt", i), "history"
			table.insert(s.files, file)
		end
		s.files[1].target = "history"
		local ui = require("review.ui")
		ui.open(s)
		local first = s.ui.old_buf
		for _ = 1, 3 do
			for _ = 1, #s.files do
				ui.move(s, 1)
			end
		end
		t.ok(not vim.api.nvim_buf_is_valid(first))
		t.ok(#s.ui.scratch <= 4, "scratch buffers must stay bounded")
		local count = 0
		for _, entry in pairs(require("review.comments").attached) do
			if entry.session == s then
				count = count + 1
			end
		end
		t.eq(count, 2)
		ui.close(s)
	end)
	t.test("ui panel navigation and comments use canonical file line order", function()
		local s = session()
		local nested, last = vim.deepcopy(s.files[1]), vim.deepcopy(s.files[1])
		nested.repo, nested.path, nested.root_path = "nested", "a", "nested/a"
		last.path, last.root_path = "z", "z"
		s.files = { nested, last, s.files[1] }
		for _, f in ipairs(s.files) do
			f.target = "history"
			f.target_content = "1\n2\n3\n4\n5\n"
		end
		local review, ui = require("review"), require("review.ui")
		review.current = s
		ui.open(s)
		t.eq(s.files[s.ui.index].root_path, "sample.txt")
		ui.move(s, 1)
		t.eq(s.files[s.ui.index].root_path, "z")
		ui.move(s, 1)
		t.eq(s.files[s.ui.index].root_path, "nested/a")
		ui.select(s, 1)
		for _, line in ipairs { 5, 4, 2 } do
			review.note { body = "comment", line = line }
		end
		vim.api.nvim_win_set_cursor(s.ui.new_win, { 2, 0 })
		review.jump_comment(1)
		t.eq(vim.api.nvim_win_get_cursor(s.ui.new_win)[1], 4)
		review.jump_comment(-1)
		t.eq(vim.api.nvim_win_get_cursor(s.ui.new_win)[1], 2)
		vim.api.nvim_win_set_cursor(s.ui.new_win, { 3, 0 })
		review.jump_comment(1)
		t.eq(vim.api.nvim_win_get_cursor(s.ui.new_win)[1], 4)
		vim.api.nvim_win_set_cursor(s.ui.new_win, { 3, 0 })
		review.jump_comment(-1)
		t.eq(vim.api.nvim_win_get_cursor(s.ui.new_win)[1], 2)
		ui.close(s)
		review.current = nil
	end)
	t.test("ui closing an empty review leaves clipboard and storage untouched", function()
		local s = session()
		local review, ui = require("review"), require("review.ui")
		local export, store = require("review.export"), require("review.store")
		local deliver, archive, delivered, archived = export.deliver, store.archive, 0, 0
		export.deliver = function()
			delivered = delivered + 1
		end
		store.archive = function()
			archived = archived + 1
		end
		vim.fn.setreg('"', "keep clipboard")
		review.current = s
		ui.open(s)
		review.close()
		export.deliver, store.archive = deliver, archive
		t.eq(delivered, 0)
		t.eq(archived, 0)
		t.eq(vim.fn.getreg('"'), "keep clipboard")
		t.eq(vim.uv.fs_stat(store.path(s.root)), nil)
	end)
	t.test("ui accepts only canonical worktree target and comment paths", function()
		local s = session()
		s.files[1].target = "working"
		s.comments = { { repo = ".", file = "sample.txt", side = "new", body = "legacy" } }
		local ui = require("review.ui")
		ui.open(s)
		t.eq(vim.bo[s.ui.new_buf].buftype, "nofile")
		local text = table.concat(vim.api.nvim_buf_get_lines(s.ui.panel_buf, 0, -1, false), "\n")
		t.ok(text:find("sample.txt (0)", 1, true))
		ui.close(s)
	end)
	t.test("ui readonly toggle preserves editing state mappings and typed actions", function()
		require("review.config").setup()
		local s = session()
		local second = vim.deepcopy(s.files[1])
		second.path, second.root_path = "z.txt", "z.txt"
		vim.fn.writefile({ "second" }, s.root .. "/z.txt")
		table.insert(s.files, second)
		vim.cmd.edit(vim.fn.fnameescape(s.root .. "/sample.txt"))
		local buf, prior_tab = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_tabpage()
		vim.keymap.set("n", "i", ":let g:prior_insert=1<CR>", { buffer = buf })
		vim.keymap.set("n", "<localleader>cc", ":let g:prior_comment=1<CR>", { buffer = buf })
		local prior_i, prior_cc =
			vim.fn.maparg("i", "n", false, true), vim.fn.maparg("<localleader>cc", "n", false, true)
		local review, ui = require("review"), require("review.ui")
		review.current = s
		ui.open(s)
		t.eq(vim.bo[buf].modifiable, false)
		t.eq(vim.bo[s.ui.old_buf].modifiable, false)
		t.ok(type(vim.fn.maparg("R", "n", false, true).callback) == "function")
		vim.api.nvim_set_current_tabpage(prior_tab)
		t.eq(vim.bo[buf].modifiable, true)
		t.eq(vim.fn.maparg("i", "n", false, true).rhs, prior_i.rhs)
		vim.api.nvim_set_current_tabpage(s.ui.tab)
		t.eq(vim.bo[buf].modifiable, false)
		ui.toggle_readonly(s)
		t.eq(vim.bo[buf].modifiable, true)
		t.eq(vim.fn.maparg("i", "n", false, true).rhs, prior_i.rhs)
		t.eq(vim.fn.maparg("q", "n"), "")
		local popup, kinds = require("review.popup"), {}
		local open = popup.open
		popup.open = function(kind)
			table.insert(kinds, kind)
		end
		for _, suffix in ipairs { "n", "s", "i", "p" } do
			vim.fn.maparg("<localleader>c" .. suffix, "n", false, true).callback()
		end
		popup.open = open
		t.eq(kinds, { "note", "suggestion", "issue", "praise" })
		ui.move(s, 1)
		t.eq(s.ui.readonly, false)
		t.eq(vim.bo[s.ui.new_buf].modifiable, true)
		t.eq(vim.bo[s.ui.old_buf].modifiable, false)
		ui.close(s)
		vim.api.nvim_set_current_buf(buf)
		t.eq(vim.bo[buf].modifiable, true)
		t.eq(vim.fn.maparg("<localleader>cc", "n", false, true).rhs, prior_cc.rhs)
		review.current = nil
	end)
	t.test("ui diff loads lazy file contents before creating buffers", function()
		local s = session()
		s.files[1].base_content, s.files[1].target_content, s.files[1].target = nil, nil, "history"
		local backend, count = require("review.session"), 0
		local load = backend.load_file
		backend.load_file = function(file)
			count = count + 1
			file.base_content, file.target_content = "loaded old\n", "loaded new\n"
			return file
		end
		require("review.ui").open(s)
		backend.load_file = load
		t.eq(count, 1)
		t.eq(vim.api.nvim_buf_get_lines(s.ui.old_buf, 0, -1, false), { "loaded old" })
		require("review.ui").close(s)
	end)
	t.test("ui outside notes load lazy binary metadata before accepting lines", function()
		local s = session()
		local file = assert(io.open(s.root .. "/sample.txt", "wb"))
		file:write("binary\0data")
		file:close()
		local review = require("review")
		review.current = s
		vim.cmd.edit(vim.fn.fnameescape(s.root .. "/sample.txt"))
		t.eq(pcall(review.note, { body = "cannot attach line" }), false)
		t.eq(#s.comments, 0)
		review.current = nil
	end)
	t.test("ui many worktree files keep user buffers and bounded attachments", function()
		local s = session()
		for i = 2, 15 do
			local file = vim.deepcopy(s.files[1])
			file.path, file.root_path = string.format("f%02d.txt", i), string.format("f%02d.txt", i)
			vim.fn.writefile({ "content" }, s.root .. "/" .. file.path)
			table.insert(s.files, file)
		end
		local ui, users = require("review.ui"), {}
		ui.open(s)
		for _ = 1, 3 do
			for _ = 1, #s.files do
				users[s.ui.new_buf] = true
				ui.move(s, 1)
				local attached = 0
				for _, entry in pairs(require("review.comments").attached) do
					if entry.session == s then
						attached = attached + 1
					end
				end
				t.eq(attached, 2)
				t.ok(#s.ui.scratch <= 3)
			end
		end
		ui.close(s)
		for buf in pairs(users) do
			t.ok(vim.api.nvim_buf_is_valid(buf))
			t.eq(vim.bo[buf].modifiable, true)
		end
		for _, entry in pairs(require("review.comments").attached) do
			t.ok(entry.session ~= s)
		end
	end)
	t.test("ui edit mappings can be disabled and preserve originally locked buffers", function()
		require("review.config").setup {
			readonly = false,
			keys = { toggle_readonly = false },
			edit_keys = { add = "X", add_note = false },
		}
		local s = session()
		vim.cmd.edit(vim.fn.fnameescape(s.root .. "/sample.txt"))
		local buf = vim.api.nvim_get_current_buf()
		vim.bo[buf].modifiable = false
		local ui = require("review.ui")
		ui.open(s)
		t.eq(vim.bo[buf].modifiable, true)
		t.ok(type(vim.fn.maparg("X", "n", false, true).callback) == "function")
		t.eq(vim.fn.maparg("<localleader>cn", "n"), "")
		t.eq(vim.fn.maparg("R", "n"), "")
		ui.close(s)
		t.eq(vim.bo[buf].modifiable, false)
		vim.bo[buf].modifiable = true
		require("review.config").setup()
	end)
	t.test("ui opens review tab and restores original buffer mappings", function()
		local s = session()
		vim.cmd.edit(vim.fn.fnameescape(s.root .. "/sample.txt"))
		local original = vim.api.nvim_get_current_buf()
		vim.keymap.set("n", "q", ":let g:review_prior = 1<CR>", { buffer = original })
		local before = vim.fn.maparg("q", "n", false, true)
		local tab = vim.api.nvim_get_current_tabpage()
		local ui = require("review.ui")
		ui.open(s)
		t.ok(vim.api.nvim_get_current_tabpage() ~= tab)
		t.eq(vim.api.nvim_win_get_buf(s.ui.new_win), original)
		t.ok(vim.wo[s.ui.old_win].diff)
		ui.close(s)
		t.eq(vim.api.nvim_get_current_tabpage(), tab)
		t.eq(vim.fn.maparg("q", "n", false, true).rhs, before.rhs)
		t.ok(vim.api.nvim_buf_is_valid(original))
	end)
	t.test("ui panel navigation guards mappings outside review and handles empty sessions", function()
		local s = session()
		local ui = require("review.ui")
		local original = vim.api.nvim_get_current_tabpage()
		ui.open(s)
		t.ok(s.ui.panel_win)
		t.ok(table.concat(vim.api.nvim_buf_get_lines(s.ui.panel_buf, 0, -1, false), "\n"):find("sample.txt", 1, true))
		vim.api.nvim_set_current_tabpage(original)
		local real = vim.api.nvim_win_get_buf(s.ui.new_win)
		t.eq(
			vim.api.nvim_buf_call(real, function()
				return vim.fn.maparg("]f", "n")
			end),
			""
		)
		vim.api.nvim_set_current_tabpage(s.ui.tab)
		ui.move(s, 1, true)
		t.eq(s.ui.index, 1)
		ui.close(s)
		s.files = {}
		ui.open(s)
		ui.move(s, -1, true)
		ui.close(s)
	end)
	t.test("ui popup submits multiline markdown with cycled type and cancels", function()
		local result
		local popup = require("review.popup").open("note", "first\nsecond", function(kind, body)
			result = { kind, body }
		end)
		t.eq(vim.bo[popup.buf].filetype, "markdown")
		popup.cycle()
		popup.submit()
		t.eq(result, { "suggestion", "first\nsecond" })
		t.ok(not vim.api.nvim_win_is_valid(popup.win))
		result = nil
		popup = require("review.popup").open("note", "", function()
			result = true
		end)
		popup.cancel()
		t.eq(result, nil)
	end)
	t.test("ui commands add range notes outside tab and reject unrelated files", function()
		local review = require("review")
		local s = session()
		s.repos = { { path = ".", dir = s.root, base = "HEAD", target = "worktree" } }
		review.current = s
		vim.cmd.edit(vim.fn.fnameescape(s.root .. "/sample.txt"))
		review.note { body = "range", line = 1, end_line = 1 }
		t.eq(s.comments[1].body, "range")
		t.eq(s.comments[1].side, "new")
		vim.cmd.enew()
		local ok = pcall(review.note, { body = "bad" })
		t.ok(not ok)
		review.current = nil
	end)
	t.test("ui command registration and dispatch forwards targets and formats", function()
		vim.cmd("runtime plugin/review.lua")
		t.eq(vim.fn.exists(":Review"), 2)
		local review = require("review")
		local saved, called = review.open
		review.open = function(target, cwd)
			called = { target, cwd }
		end
		vim.cmd("Review A...B")
		t.eq(called[1], "A...B")
		review.open = saved
		t.ok(vim.tbl_contains(review.complete("pre", "Review pre"), "preview"))
	end)
	t.test("ui comment actions edit delete list navigate review and close", function()
		local review, ui = require("review"), require("review.ui")
		local s = session()
		review.current = s
		ui.open(s)
		local comment = review.note { body = "first" }
		local popup = review.edit()
		vim.api.nvim_buf_set_lines(popup.buf, 0, -1, false, { "edited" })
		popup.submit()
		t.eq(comment.body, "edited")
		review.list()
		t.eq(#vim.fn.getqflist(), 1)
		vim.cmd("cclose")
		vim.api.nvim_set_current_win(s.ui.old_win)
		review.note { body = "old comment", line = 1 }
		vim.api.nvim_set_current_win(s.ui.new_win)
		review.jump_comment(1)
		t.eq(vim.api.nvim_get_current_win(), s.ui.old_win)
		review.delete()
		t.eq(#s.comments, 1)
		vim.api.nvim_set_current_win(s.ui.new_win)
		review.reviewed()
		t.ok(require("review.session").is_reviewed(s, s.files[1]))
		local export = require("review.export")
		local deliver, calls = export.deliver, 0
		export.deliver = function()
			calls = calls + 1
			return "export"
		end
		review.close()
		export.deliver = deliver
		t.eq(calls, 1)
		t.eq(#s.comments, 0)
		t.eq(s.ui, nil)
	end)
	t.test("ui historical binary deleted panes stay scratch and manual tab close cleans up", function()
		local s = session()
		s.files[1].target = "abc123"
		local ui = require("review.ui")
		ui.open(s)
		local buf = vim.api.nvim_win_get_buf(s.ui.new_win)
		t.eq(vim.bo[buf].buftype, "nofile")
		t.eq(vim.bo[buf].modifiable, false)
		s.files[1].target = "worktree"
		s.files[1].status = "D"
		ui.select(s, 1)
		t.eq(vim.bo[vim.api.nvim_win_get_buf(s.ui.new_win)].buftype, "nofile")
		s.files[1].status, s.files[1].base_content = "M", "old\0binary"
		ui.select(s, 1)
		t.eq(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(s.ui.new_win), 0, -1, false), { "Binary file" })
		vim.cmd("tabclose")
		t.eq(s.ui, nil)
		t.ok(not vim.api.nvim_buf_is_valid(buf))
	end)
	t.test("ui quickfix selection navigates to old side without editing worktree", function()
		local review, ui = require("review"), require("review.ui")
		local s = session()
		review.current = s
		ui.open(s)
		vim.api.nvim_set_current_win(s.ui.old_win)
		review.note { body = "old side" }
		review.list()
		local mapping = vim.fn.maparg("<CR>", "n", false, true)
		t.ok(type(mapping.callback) == "function")
		mapping.callback()
		t.eq(vim.api.nvim_get_current_win(), s.ui.old_win)
		ui.close(s)
		review.current = nil
	end)
	t.test("ui symlinks stay scratch and submodule panes retain commit descriptions", function()
		local s = session()
		s.files[1].target_mode = "120000"
		s.files[1].target_content = "../outside"
		local ui = require("review.ui")
		ui.open(s)
		t.eq(vim.bo[vim.api.nvim_win_get_buf(s.ui.new_win)].buftype, "nofile")
		s.files[1].kind = "submodule"
		s.files[1].target_content = "Subproject commit abc123\n"
		ui.select(s, 1)
		t.eq(
			vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(s.ui.new_win), 0, -1, false),
			{ "Subproject commit abc123" }
		)
		ui.close(s)
	end)
	t.test("ui panel groups interleaved repository paths once", function()
		local s = session()
		local nested = vim.deepcopy(s.files[1])
		nested.repo, nested.path, nested.root_path = "nested", "b.txt", "nested/b.txt"
		nested.target = "abc123"
		local last = vim.deepcopy(s.files[1])
		last.path, last.root_path, last.target = "z.txt", "z.txt", "abc123"
		s.files = { s.files[1], nested, last }
		local ui = require("review.ui")
		ui.open(s)
		local headings = {}
		for _, line in ipairs(vim.api.nvim_buf_get_lines(s.ui.panel_buf, 0, -1, false)) do
			if line == " ." or line == " nested" then
				table.insert(headings, line)
			end
		end
		t.eq(headings, { " .", " nested" })
		ui.close(s)
	end)
	t.test("ui closing keeps unsaved working buffers without requiring hidden", function()
		local s = session()
		local ui = require("review.ui")
		local hidden = vim.o.hidden
		vim.o.hidden = false
		ui.open(s)
		local buf = vim.api.nvim_win_get_buf(s.ui.new_win)
		ui.toggle_readonly(s)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved edit" })
		ui.close(s)
		t.eq(vim.o.hidden, false)
		t.ok(vim.bo[buf].modified)
		t.eq(vim.api.nvim_buf_get_lines(buf, 0, -1, false), { "unsaved edit" })
		vim.o.hidden = hidden
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("ui export completion supports builtin and configured formats", function()
		local review = require("review")
		review.setup { export = { formats = {
			custom = function()
				return "custom"
			end,
		} } }
		t.ok(vim.tbl_contains(review.complete("j", "Review export j"), "json"))
		t.ok(vim.tbl_contains(review.complete("c", "Review preview c"), "custom"))
		review.setup()
	end)
	t.test("ui attaches saved notes on buffer entry and outside historical notes use worktree", function()
		local review = require("review")
		review.setup()
		local s = session()
		s.repos = { { path = ".", dir = s.root, base = "HEAD", target = "abc123" } }
		s.files[1].target = "abc123"
		review.current = s
		vim.cmd.edit(vim.fn.fnameescape(s.root .. "/sample.txt"))
		local buf = vim.api.nvim_get_current_buf()
		local comment = review.note { body = "live note" }
		t.eq(comment.target, "worktree")
		t.eq(require("review.export").snapshot(s).comments[1].stale, false)
		local ns = require("review.comments").namespace
		vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
		vim.cmd.enew()
		vim.cmd.buffer(buf)
		t.ok(#vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {}) > 0)
		review.current = nil
	end)
	t.test("ui panel file notes never attach to panel and reject panel line notes", function()
		local s = session()
		local review, ui = require("review"), require("review.ui")
		review.current = s
		ui.open(s)
		vim.api.nvim_set_current_win(s.ui.panel_win)
		t.ok(not pcall(review.note, { body = "bad line" }))
		review.note { body = "file note", file = true }
		t.eq(s.comments[1].line, 0)
		t.eq(require("review.comments").attached[s.ui.panel_buf], nil)
		ui.close(s)
		review.current = nil
	end)
	t.test("ui note-only comment navigation cannot misattribute following notes", function()
		local s = session()
		s.repos = { { path = ".", dir = s.root, base = "HEAD", target = "worktree" } }
		vim.fn.writefile({ "unchanged" }, s.root .. "/other.txt")
		local review, ui = require("review"), require("review.ui")
		review.current = s
		ui.open(s)
		review.goto_comment { repo = ".", path = "other.txt", root_path = "other.txt", side = "new", line = 1 }
		local note = review.note { body = "correct file" }
		t.eq(note.path, "other.txt")
		ui.close(s)
		review.current = nil
	end)
	t.test("ui replacing session detaches old annotation writers", function()
		local review = require("review")
		local first, second = session(), session()
		review.current = first
		require("review.ui").open(first)
		local buf = vim.api.nvim_win_get_buf(first.ui.new_win)
		review.note { body = "first session" }
		local backend = require("review.session")
		local build = backend.build
		backend.build = function()
			return second
		end
		review.open()
		backend.build = build
		t.eq(require("review.comments").attached[buf], nil)
		require("review.ui").close(second)
		review.current = nil
	end)
	t.test("ui navigation preserves unsaved file buffers with nohidden", function()
		local s = session()
		local next_file = vim.deepcopy(s.files[1])
		next_file.path, next_file.root_path = "second.txt", "second.txt"
		vim.fn.writefile({ "second" }, s.root .. "/second.txt")
		table.insert(s.files, next_file)
		local hidden = vim.o.hidden
		vim.o.hidden = false
		local ui = require("review.ui")
		ui.open(s)
		local buf = s.ui.new_buf
		ui.toggle_readonly(s)
		vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "unsaved" })
		ui.move(s, 1)
		t.eq(s.ui.index, 2)
		t.ok(vim.bo[buf].modified)
		ui.close(s)
		vim.o.hidden = hidden
		vim.api.nvim_buf_delete(buf, { force = true })
	end)
	t.test("ui panel shows root relative paths and submodule commit summaries", function()
		local s = session()
		local nested = vim.deepcopy(s.files[1])
		nested.repo, nested.path, nested.root_path = "vendor/lib", "a.lua", "vendor/lib/a.lua"
		nested.target = "abc123"
		local sub = vim.deepcopy(s.files[1])
		sub.path, sub.root_path, sub.kind = "sub", "sub", "submodule"
		sub.base_content = "Subproject commit a1b2c3d456789\n"
		sub.target_content = "Subproject commit d4e5f6a789012\n"
		s.files = { s.files[1], nested, sub }
		local ui = require("review.ui")
		ui.open(s)
		local text = table.concat(vim.api.nvim_buf_get_lines(s.ui.panel_buf, 0, -1, false), "\n")
		t.ok(text:find("vendor/lib/a.lua", 1, true))
		t.ok(text:find("sub (submodule a1b2c3d → d4e5f6a)", 1, true))
		sub.base_content = ""
		require("review.ui.panel").render(s)
		text = table.concat(vim.api.nvim_buf_get_lines(s.ui.panel_buf, 0, -1, false), "\n")
		t.ok(text:find("sub (submodule ∅ → d4e5f6a)", 1, true))
		ui.close(s)
	end)
end
