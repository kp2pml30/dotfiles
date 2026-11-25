local M = {}
local check = require("review.errors").check
function M.path(root)
	local name = root:gsub("[^%w._-]", "_")
	return vim.fn.stdpath("data") .. "/review/" .. name:sub(-160) .. "-" .. vim.fn.sha256(root):sub(1, 16) .. ".json"
end
function M.save(session)
	local path = M.path(session.root)
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	local data = { version = 1, root = session.root, comments = session.comments, reviewed = session.reviewed }
	local temp = path .. "." .. tostring(vim.uv.hrtime()) .. ".tmp"
	local fd = check(vim.uv.fs_open(temp, "w", 384))
	local encoded = vim.json.encode(data)
	local count, err = vim.uv.fs_write(fd, encoded, 0)
	local closed, close_err = vim.uv.fs_close(fd)
	if count ~= #encoded or not closed then
		vim.uv.fs_unlink(temp)
		error(err or close_err or "Short write saving review", 0)
	end
	local renamed, rename_err = vim.uv.fs_rename(temp, path)
	if not renamed then
		vim.uv.fs_unlink(temp)
		error(rename_err, 0)
	end
end
function M.load(session)
	local path = M.path(session.root)
	if not vim.uv.fs_stat(path) then
		return session
	end
	local ok, data = pcall(function()
		return vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
	end)
	if
		not ok
		or type(data) ~= "table"
		or data.version ~= 1
		or data.root ~= session.root
		or type(data.comments) ~= "table"
	then
		error("Invalid review store: " .. path, 0)
	end
	session.comments, session.reviewed = data.comments, data.reviewed or {}
	return session
end
function M.archive(session)
	M.save(session)
	local path = M.path(session.root)
	local directory = vim.fs.dirname(path) .. "/archive"
	vim.fn.mkdir(directory, "p")
	local archive = directory .. "/" .. os.time() .. "-" .. vim.uv.hrtime() .. "-" .. vim.fs.basename(path)
	check(vim.uv.fs_rename(path, archive))
	for name, kind in vim.fs.dir(directory) do
		local candidate = directory .. "/" .. name
		local stat = kind == "file" and vim.uv.fs_stat(candidate)
		if stat and stat.mtime.sec < os.time() - 30 * 86400 then
			vim.uv.fs_unlink(candidate)
		end
	end
	session.comments, session.reviewed = {}, {}
	M.save(session)
	return archive
end
return M
