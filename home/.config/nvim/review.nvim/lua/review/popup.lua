local M = {}

function M.open(initial_type, body, callback)
	local api = vim.api
	local config = require("review.config").get()
	local types = {}
	for _, kind in ipairs { "note", "suggestion", "issue", "praise" } do
		if config.comment_types[kind] then
			table.insert(types, kind)
		end
	end
	for _, kind in ipairs(vim.tbl_keys(config.comment_types)) do
		if not vim.tbl_contains(types, kind) then
			table.insert(types, kind)
		end
	end
	local index = 1
	for i, kind in ipairs(types) do
		if kind == initial_type then
			index = i
		end
	end
	local width = math.max(1, math.min(72, vim.o.columns - 4))
	local height = math.max(1, math.min(10, vim.o.lines - 4))
	local popup = { buf = api.nvim_create_buf(false, true) }
	vim.bo[popup.buf].bufhidden = "wipe"
	vim.bo[popup.buf].filetype = "markdown"
	api.nvim_buf_set_lines(popup.buf, 0, -1, false, vim.split(body or "", "\n", { plain = true }))
	popup.win = api.nvim_open_win(popup.buf, true, {
		relative = "editor",
		width = width,
		height = height,
		row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
		col = math.floor((vim.o.columns - width) / 2),
		style = "minimal",
		border = "rounded",
		title = " " .. (types[index] or "note") .. " ",
	})
	local closed = false
	function popup.cancel()
		if closed then
			return
		end
		closed = true
		vim.cmd("stopinsert")
		if api.nvim_win_is_valid(popup.win) then
			api.nvim_win_close(popup.win, true)
		end
	end
	function popup.submit()
		if closed then
			return
		end
		local text = table.concat(api.nvim_buf_get_lines(popup.buf, 0, -1, false), "\n")
		if not text:find("%S") then
			return
		end
		popup.cancel()
		callback(types[index] or "note", text)
	end
	function popup.cycle()
		if closed or #types == 0 then
			return
		end
		index = index % #types + 1
		api.nvim_win_set_config(popup.win, { title = " " .. types[index] .. " " })
	end
	local function map(mode, key, fn)
		if key then
			vim.keymap.set(mode, key, fn, { buffer = popup.buf, silent = true })
		end
	end
	map({ "n", "i" }, config.keys.popup_submit, popup.submit)
	map("n", "<CR>", popup.submit)
	map("n", config.keys.popup_cancel, popup.cancel)
	map("n", "<Esc>", popup.cancel)
	map({ "n", "i" }, config.keys.popup_cycle, popup.cycle)
	vim.cmd("startinsert")
	return popup
end

return M
