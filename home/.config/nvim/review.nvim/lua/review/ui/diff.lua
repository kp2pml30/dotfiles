local M = {}

function M.scratch(s, file, side)
	local buf = vim.api.nvim_create_buf(false, true)
	local content = file[side == "old" and "base_content" or "target_content"] or ""
	if file.binary or file.kind == "unavailable" then
		content = file.message or (file.binary and "Binary file" or "Unavailable file")
	elseif file.kind == "submodule" and content == "" then
		content = file.message or "Submodule absent on this side"
	end
	local lines = vim.split(content, "\n", { plain = true })
	if #lines > 1 and lines[#lines] == "" then
		table.remove(lines)
	end
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].filetype = vim.filetype.match { filename = file.path } or ""
	vim.bo[buf].modifiable = false
	vim.bo[buf].readonly = true
	table.insert(s.ui.scratch, buf)
	return buf
end

function M.show(s, file)
	require("review.session").load_file(file)
	local previous = { s.ui.old_buf, s.ui.new_buf }
	for _, win in ipairs { s.ui.old_win, s.ui.new_win } do
		vim.api.nvim_win_call(win, function()
			vim.cmd("diffoff")
		end)
	end
	for _, buf in ipairs(previous) do
		require("review.comments").detach_buffer(s, buf)
	end
	local old = M.scratch(s, file, "old")
	local new
	local working = file.target == "worktree"
	if working and file.kind == "file" and not file.binary and file.status ~= "D" and file.target_mode ~= "120000" then
		new = vim.fn.bufadd(s.root .. "/" .. file.root_path)
		vim.fn.bufload(new)
	else
		new = M.scratch(s, file, "new")
	end
	vim.api.nvim_win_set_buf(s.ui.old_win, old)
	vim.api.nvim_win_call(s.ui.new_win, function()
		vim.cmd("hide buffer " .. new)
	end)
	for _, win in ipairs { s.ui.old_win, s.ui.new_win } do
		vim.api.nvim_win_call(win, function()
			vim.cmd("diffthis")
		end)
	end
	for _, buf in ipairs(previous) do
		for index = #s.ui.scratch, 1, -1 do
			if s.ui.scratch[index] == buf then
				table.remove(s.ui.scratch, index)
				if vim.api.nvim_buf_is_valid(buf) then
					vim.api.nvim_buf_delete(buf, { force = true })
				end
			end
		end
	end
	return old, new
end

return M
