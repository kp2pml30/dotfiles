local M = { current = nil }
local api = vim.api
local check = require("review.errors").check

local function track_buffers()
	if M.group then
		return
	end
	M.group = api.nvim_create_augroup("ReviewBufferAnnotations", { clear = true })
	api.nvim_create_autocmd("BufEnter", {
		group = M.group,
		callback = function(ev)
			if not M.current or vim.bo[ev.buf].buftype ~= "" then
				return
			end
			local ok, file, side = pcall(M.context, ev.buf)
			if ok then
				require("review.comments").attach(M.current, ev.buf, file, side)
			end
		end,
	})
end

function M.setup(opts)
	track_buffers()
	return require("review.config").setup(opts)
end

function M.open(target, cwd)
	track_buffers()
	if M.current then
		local previous = M.current
		require("review.comments").detach(previous)
		M.current = nil
		if previous.ui then
			require("review.ui").close(previous)
		end
	end
	local s = require("review.session").build(cwd or vim.fn.getcwd(), target, require("review.config").get())
	require("review.store").load(s)
	M.current = s
	require("review.ui").open(s)
	return s
end

local function current()
	check(M.current, "No active review; run :Review first")
	return M.current
end

function M.context(external_buf)
	local s, buf = current(), external_buf or api.nvim_get_current_buf()
	if not external_buf and s.ui and api.nvim_get_current_tabpage() == s.ui.tab then
		local win = api.nvim_get_current_win()
		if win == s.ui.old_win or win == s.ui.new_win or win == s.ui.panel_win then
			local file = s.files[s.ui.index]
			check(file, "No file selected")
			if win == s.ui.panel_win then
				return file, "new", nil
			end
			if buf == s.ui.old_buf or buf == s.ui.new_buf then
				return file, win == s.ui.old_win and "old" or "new", buf
			end
		end
	end
	local name = api.nvim_buf_get_name(buf)
	check(name ~= "" and vim.bo[buf].buftype == "", "Notes require a file buffer")
	name = vim.uv.fs_realpath(name) or vim.fs.normalize(name)
	local root = vim.uv.fs_realpath(s.root) or vim.fs.normalize(s.root)
	check(name:sub(1, #root + 1) == root .. "/", "File is outside this review")
	local root_path = name:sub(#root + 2)
	for _, file in ipairs(s.files) do
		if file.root_path == root_path then
			local working = vim.tbl_extend("force", {}, file, { target = "worktree" })
			return working, "new", buf
		end
	end
	local repo
	for _, candidate in ipairs(s.repos) do
		local dir = vim.uv.fs_realpath(candidate.dir) or vim.fs.normalize(candidate.dir)
		if name:sub(1, #dir + 1) == dir .. "/" and (not repo or #dir > #repo.dir) then
			repo = candidate
		end
	end
	check(repo, "File is not in a review repository")
	return {
		repo = repo.path,
		path = name:sub(#repo.dir + 2),
		root_path = root_path,
		base = repo.base,
		target = "worktree",
		kind = "file",
	},
		"new",
		buf
end

function M.refresh()
	local s = current()
	require("review.comments").refresh(s)
	if s.ui then
		require("review.ui.panel").render(s)
	end
end

function M.note(opts)
	opts = opts or {}
	local s = current()
	local file, side, buf = M.context()
	require("review.session").load_file(file)
	check(buf or opts.file, "Select a diff pane for line comments")
	local line = opts.file and 0 or opts.line or api.nvim_win_get_cursor(0)[1]
	local last = opts.file and 0 or opts.end_line or line
	check(line == 0 or (not file.binary and file.kind == "file"), "This entry only supports file comments")
	local function add(kind, body)
		local comment = require("review.comments").add(
			s,
			file,
			{ side = side, line = line, end_line = last, type = kind, body = body, buf = buf }
		)
		if M.current == s then
			M.refresh()
		end
		return comment
	end
	if opts.body then
		return add(opts.type or "note", opts.body)
	end
	return require("review.popup").open(opts.type or "note", "", add)
end

local function at_cursor()
	local s = current()
	local file, side, buf = M.context()
	if buf then
		require("review.comments").sync(s, buf)
	end
	return require("review.comments").at(s, file, side, api.nvim_win_get_cursor(0)[1])
end

function M.edit()
	local s, comment = current(), at_cursor()
	if not comment then
		return
	end
	return require("review.popup").open(comment.type, comment.body, function(kind, body)
		require("review.comments").update(s, comment.id, { type = kind, body = body })
		if M.current == s then
			M.refresh()
		end
	end)
end

function M.delete()
	local comment = at_cursor()
	if comment then
		require("review.comments").delete(current(), comment.id)
		M.refresh()
	end
end

function M.list()
	local s = current()
	require("review.comments").list(s)
	vim.cmd("copen")
	if s.ui and api.nvim_get_current_tabpage() == s.ui.tab then
		s.ui.quickfix_buf = api.nvim_get_current_buf()
		require("review.ui").bind(s)
	end
end

function M.quickfix_select()
	local entry = vim.fn.getqflist()[api.nvim_win_get_cursor(0)[1]]
	if not entry or not entry.user_data then
		return
	end
	for _, comment in ipairs(current().comments) do
		if comment.id == entry.user_data.review_id then
			M.goto_comment(comment)
			return
		end
	end
end

function M.jump_comment(direction)
	local s = current()
	if #s.comments == 0 then
		return
	end
	local comment = at_cursor()
	local ordered = vim.list_extend({}, s.comments)
	local function before(a, b)
		if a.repo ~= b.repo then
			return a.repo < b.repo
		end
		if a.path ~= b.path then
			return a.path < b.path
		end
		if a.line ~= b.line then
			return a.line < b.line
		end
		if a.side ~= b.side then
			return a.side < b.side
		end
		return (a.id or "") < (b.id or "")
	end
	table.sort(ordered, before)
	if not comment then
		local file, side = M.context()
		local position = { repo = file.repo, path = file.path, side = side, line = api.nvim_win_get_cursor(0)[1] }
		for offset = 1, #ordered do
			local item = ordered[direction > 0 and offset or #ordered - offset + 1]
			if (direction > 0 and before(position, item)) or (direction < 0 and before(item, position)) then
				M.goto_comment(item)
				return
			end
		end
	end
	local index = direction > 0 and 0 or 1
	for i, item in ipairs(ordered) do
		if comment and item.id == comment.id then
			index = i
			break
		end
	end
	M.goto_comment(ordered[(index - 1 + direction) % #ordered + 1])
end

function M.goto_comment(next_comment)
	local s = current()
	if s.ui and api.nvim_tabpage_is_valid(s.ui.tab) then
		api.nvim_set_current_tabpage(s.ui.tab)
		for i, file in ipairs(s.files) do
			if file.repo == next_comment.repo and file.path == next_comment.path then
				require("review.ui").select(s, i)
				api.nvim_set_current_win(next_comment.side == "old" and s.ui.old_win or s.ui.new_win)
				api.nvim_win_set_cursor(0, { math.min(math.max(next_comment.line, 1), api.nvim_buf_line_count(0)), 0 })
				return
			end
		end
	end
	if s.ui and api.nvim_get_current_tabpage() == s.ui.tab then
		vim.cmd("tabnew")
	end
	vim.cmd("hide edit " .. vim.fn.fnameescape(s.root .. "/" .. next_comment.root_path))
	api.nvim_win_set_cursor(0, { math.min(math.max(next_comment.line, 1), api.nvim_buf_line_count(0)), 0 })
end

function M.reviewed()
	local s, file = current(), M.context()
	local marked = require("review.session").toggle_reviewed(s, file)
	require("review.store").save(s)
	M.refresh()
	if marked and s.ui then
		require("review.ui").move(s, 1, true)
	end
end

function M.export(format)
	return require("review.export").deliver(current(), format)
end
function M.preview(format)
	return require("review.export").preview(current(), format)
end

function M.clear()
	require("review.store").archive(current())
	M.refresh()
end

function M.close()
	local s = current()
	if #s.comments > 0 then
		M.export()
		M.clear()
	end
	require("review.comments").detach(s)
	M.current = nil
	require("review.ui").close(s)
end

function M.help()
	local s = M.current
	local editable = s and s.ui and not s.ui.readonly
	local lines = { "Review Keys — " .. (editable and "Edit Mode (Worktree Pane)" or "Readonly Mode"), "" }
	local keys = require("review.ui").bindings(editable)
	local actions = vim.tbl_keys(keys)
	table.sort(actions)
	for _, action in ipairs(actions) do
		local key = keys[action]
		if key and not action:match("^popup_") then
			table.insert(lines, key .. "  " .. action:gsub("_", " "))
		end
	end
	if editable then
		table.insert(lines, "\nPanel and historical panes retain readonly bindings")
	end
	vim.notify(table.concat(lines, "\n"), vim.log.levels.INFO, { title = "Review" })
end

function M.complete(lead, command)
	local choices = { "open", "note", "edit", "delete", "list", "export", "preview", "close", "clear", "help" }
	if command:match("^%s*Review%s+export%s") or command:match("^%s*Review%s+preview%s") then
		choices = vim.tbl_keys(require("review.export").formats())
		table.sort(choices)
	end
	return vim.tbl_filter(function(value)
		return value:sub(1, #lead) == lead
	end, choices)
end

function M.command(opts)
	local args = opts.fargs or {}
	local action = args[1]
	if not action or action == "open" then
		return M.open(args[2])
	end
	if action == "note" then
		return M.note(opts.range and opts.range > 0 and { line = opts.line1, end_line = opts.line2 } or {})
	end
	if action == "export" or action == "preview" then
		return M[action](args[2])
	end
	if vim.tbl_contains({ "edit", "delete", "list", "close", "clear", "help" }, action) then
		return M[action]()
	end
	local path = vim.fn.expand(table.concat(args, " "))
	if vim.fn.isdirectory(path) == 1 then
		return M.open(nil, path)
	end
	return M.open(table.concat(args, " "))
end

return M
