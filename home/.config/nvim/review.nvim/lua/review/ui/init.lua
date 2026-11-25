local M = {}
local api = vim.api

local function restore_maps(s)
	for buf, maps in pairs(s.ui.maps) do
		if api.nvim_buf_is_valid(buf) then
			api.nvim_buf_call(buf, function()
				for index = #maps, 1, -1 do
					local map = maps[index]
					pcall(vim.keymap.del, map.mode, map.key, { buffer = buf })
					if map.prior and map.prior.buffer == 1 then
						vim.fn.mapset(map.mode, false, map.prior)
					end
				end
			end)
		end
	end
	s.ui.maps = {}
end

function M.restore(s)
	restore_maps(s)
	for buf, modifiable in pairs(s.ui.modifiable or {}) do
		if api.nvim_buf_is_valid(buf) then
			vim.bo[buf].modifiable = modifiable
		end
	end
	s.ui.modifiable = {}
end

function M.map(s, buf, mode, key, callback)
	if not key or key == "" then
		return
	end
	s.ui.maps[buf] = s.ui.maps[buf] or {}
	local prior = api.nvim_buf_call(buf, function()
		return vim.fn.maparg(key, mode, false, true)
	end)
	table.insert(s.ui.maps[buf], { key = key, mode = mode, prior = prior })
	vim.keymap.set(mode, key, function()
		if api.nvim_get_current_tabpage() == s.ui.tab then
			callback()
		end
	end, { buffer = buf, silent = true })
end

function M.bindings(editable)
	local config = require("review.config").get()
	local keys = vim.deepcopy(editable and config.edit_keys or config.keys)
	for _, action in ipairs { "next_file", "prev_file", "next_comment", "prev_comment" } do
		keys[action] = config.keys[action]
	end
	return keys
end

function M.bind(s)
	restore_maps(s)
	local buffers = {}
	for _, win in ipairs { s.ui.old_win, s.ui.new_win, s.ui.panel_win } do
		buffers[api.nvim_win_get_buf(win)] = true
	end
	for buf in pairs(buffers) do
		local real = buf == s.ui.new_buf and vim.bo[buf].buftype == ""
		local actions = M.bindings(real and not s.ui.readonly)
		if real then
			if s.ui.modifiable[buf] == nil then
				s.ui.modifiable[buf] = vim.bo[buf].modifiable
			end
			vim.bo[buf].modifiable = not s.ui.readonly
		end
		M.map(s, buf, "n", actions.toggle_readonly, function()
			M.toggle_readonly(s)
		end)
		M.map(s, buf, "n", actions.close, function()
			require("review").close()
		end)
		M.map(s, buf, "n", actions.next_file, function()
			M.move(s, 1)
		end)
		M.map(s, buf, "n", actions.prev_file, function()
			M.move(s, -1)
		end)
		M.map(s, buf, "n", actions.next_unreviewed, function()
			M.move(s, 1, true)
		end)
		M.map(s, buf, "n", actions.prev_unreviewed, function()
			M.move(s, -1, true)
		end)
		local review = require("review")
		M.map(s, buf, "n", actions.add, function()
			review.note()
		end)
		M.map(s, buf, "x", actions.add, function()
			local first, last = vim.fn.line("v"), vim.fn.line(".")
			api.nvim_feedkeys(api.nvim_replace_termcodes("<Esc>", true, false, true), "nx", false)
			review.note { line = math.min(first, last), end_line = math.max(first, last) }
		end)
		for _, kind in ipairs { "note", "suggestion", "issue", "praise" } do
			M.map(s, buf, "n", actions["add_" .. kind], function()
				review.note { type = kind }
			end)
		end
		M.map(s, buf, "n", actions.file, function()
			review.note { file = true }
		end)
		for _, action in ipairs { "edit", "delete", "list", "reviewed", "help" } do
			M.map(s, buf, "n", actions[action], review[action])
		end
		M.map(s, buf, "n", actions.next_comment, function()
			review.jump_comment(1)
		end)
		M.map(s, buf, "n", actions.prev_comment, function()
			review.jump_comment(-1)
		end)
		M.map(s, buf, "n", actions.export, function()
			review.export()
			review.preview()
		end)
	end
	if s.ui.quickfix_buf and api.nvim_buf_is_valid(s.ui.quickfix_buf) then
		M.map(s, s.ui.quickfix_buf, "n", "<CR>", function()
			require("review").quickfix_select()
		end)
	end
	M.map(s, s.ui.panel_buf, "n", "<CR>", function()
		local index = s.ui.rows[api.nvim_win_get_cursor(s.ui.panel_win)[1]]
		if index then
			M.select(s, index)
		end
	end)
end

function M.toggle_readonly(s)
	s.ui.readonly = not s.ui.readonly
	M.bind(s)
end

function M.select(s, index)
	if not s.files[index] then
		return
	end
	if s.ui.file == s.files[index] then
		restore_maps(s)
	else
		M.restore(s)
	end
	s.ui.file = s.files[index]
	s.ui.index = index
	local old, new = require("review.ui.diff").show(s, s.files[index])
	s.ui.old_buf, s.ui.new_buf = old, new
	local ok, comments = pcall(require, "review.comments")
	if ok then
		comments.attach(s, old, s.files[index], "old")
		comments.attach(s, new, s.files[index], "new")
	end
	require("review.ui.panel").render(s)
	M.bind(s)
	api.nvim_set_current_win(s.ui.new_win)
end

function M.move(s, direction, unreviewed)
	if #s.files == 0 then
		return
	end
	for offset = 1, #s.files do
		local index = (s.ui.index - 1 + direction * offset) % #s.files + 1
		if not unreviewed or not require("review.session").is_reviewed(s, s.files[index]) then
			M.select(s, index)
			return
		end
	end
end

function M.open(s)
	if s.ui and api.nvim_tabpage_is_valid(s.ui.tab) then
		api.nvim_set_current_tabpage(s.ui.tab)
		return
	end
	require("review.session").sort_files(s.files)
	local previous = api.nvim_get_current_tabpage()
	vim.cmd("tabnew")
	s.ui = {
		tab = api.nvim_get_current_tabpage(),
		previous = previous,
		scratch = { api.nvim_get_current_buf() },
		maps = {},
		modifiable = {},
		readonly = require("review.config").get().readonly,
		index = 1,
	}
	s.ui.old_win = api.nvim_get_current_win()
	vim.cmd("rightbelow vsplit")
	s.ui.new_win = api.nvim_get_current_win()
	api.nvim_set_current_win(s.ui.old_win)
	vim.cmd("leftabove 32vnew")
	s.ui.panel_win = api.nvim_get_current_win()
	s.ui.panel_buf = api.nvim_get_current_buf()
	vim.bo[s.ui.panel_buf].buftype = "nofile"
	vim.bo[s.ui.panel_buf].bufhidden = "hide"
	vim.bo[s.ui.panel_buf].swapfile = false
	vim.bo[s.ui.panel_buf].filetype = "review"
	table.insert(s.ui.scratch, s.ui.panel_buf)
	vim.wo[s.ui.panel_win].winfixwidth = true
	if s.files[1] then
		M.select(s, 1)
	else
		require("review.ui.panel").render(s)
		M.bind(s)
	end
	s.ui.group = api.nvim_create_augroup("ReviewTab" .. s.ui.tab, { clear = true })
	api.nvim_create_autocmd("TabLeave", {
		group = s.ui.group,
		callback = function()
			M.restore(s)
		end,
	})
	api.nvim_create_autocmd("TabEnter", {
		group = s.ui.group,
		callback = function()
			if api.nvim_get_current_tabpage() == s.ui.tab then
				M.bind(s)
			end
		end,
	})
	api.nvim_create_autocmd("TabClosed", {
		group = s.ui.group,
		callback = function()
			if s.ui and not api.nvim_tabpage_is_valid(s.ui.tab) then
				M.close(s)
			end
		end,
	})
end

function M.close(s)
	if not s or not s.ui then
		return
	end
	local ui = s.ui
	M.restore(s)
	for _, win in ipairs { ui.old_win, ui.new_win } do
		if api.nvim_win_is_valid(win) then
			api.nvim_win_call(win, function()
				vim.cmd("diffoff")
			end)
		end
	end
	for _, buf in ipairs { ui.old_buf, ui.new_buf } do
		require("review.comments").detach_buffer(s, buf)
	end
	api.nvim_del_augroup_by_id(ui.group)
	if api.nvim_tabpage_is_valid(ui.tab) then
		if #api.nvim_list_tabpages() == 1 then
			vim.cmd("tabnew")
		end
		api.nvim_set_current_tabpage(ui.tab)
		vim.cmd("hide tabclose")
	end
	for _, buf in ipairs(ui.scratch) do
		if api.nvim_buf_is_valid(buf) then
			api.nvim_buf_delete(buf, { force = true })
		end
	end
	if api.nvim_tabpage_is_valid(ui.previous) then
		api.nvim_set_current_tabpage(ui.previous)
	end
	s.ui = nil
end

return M
