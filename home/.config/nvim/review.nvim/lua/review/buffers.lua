local M = {}
function M.find(path)
	for _, buf in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) == path then
			return buf
		end
	end
end
function M.text(buf)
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
	local separator = vim.bo[buf].fileformat == "dos" and "\r\n" or (vim.bo[buf].fileformat == "mac" and "\r" or "\n")
	return table.concat(lines, separator) .. (vim.bo[buf].endofline and separator or "")
end
function M.read(path)
	local stat = vim.uv.fs_lstat(path)
	if stat and stat.type == "link" then
		return vim.uv.fs_readlink(path)
	end
	local buf = M.find(path)
	if buf and vim.api.nvim_buf_is_loaded(buf) then
		return M.text(buf)
	end
	if not stat or stat.type ~= "file" then
		return
	end
	local fd = vim.uv.fs_open(path, "r", 0)
	if not fd then
		return
	end
	local text = vim.uv.fs_read(fd, stat.size, 0)
	vim.uv.fs_close(fd)
	return text
end
return M
