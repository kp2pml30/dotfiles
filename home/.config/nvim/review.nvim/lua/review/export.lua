local M = {}
local check = require("review.errors").check
local function lines(text)
	return vim.split(text or "", "\n", { plain = true })
end
function M.snapshot(session)
	local comments = require("review.comments")
	for buf, a in pairs(comments.attached) do
		if a.session == session then
			comments.sync(session, buf)
		end
	end
	local result = { version = 1, root = session.root, repos = {}, comments = vim.deepcopy(session.comments) }
	for _, repo in ipairs(session.repos) do
		table.insert(result.repos, { path = repo.path, base = repo.base, target = repo.target, parent = repo.parent })
	end
	table.sort(result.comments, function(a, b)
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
		return a.id < b.id
	end)
	for _, c in ipairs(result.comments) do
		c.stale = require("review.anchor").stale(session, c)
		local context = require("review.config").get().export.context
		if context > 0 and c.line > 0 and not c.stale then
			local text = require("review.anchor").text(session, c)
			if text and not text:find("\0", 1, true) then
				local code = lines(text)
				if text:sub(-1) == "\n" then
					table.remove(code)
				end
				local first, last = math.max(1, c.line - context), math.min(#code, c.end_line + context)
				c.context =
					{ start_line = first, lines = {}, language = vim.filetype.match { filename = c.path } or "" }
				for i = first, last do
					table.insert(c.context.lines, code[i])
				end
			end
		end
	end
	return result
end
function M.markdown(review)
	local out = { require("review.config").get().export.header, "" }
	for i, c in ipairs(review.comments) do
		local location = c.root_path
		if c.line > 0 then
			location = location .. ":" .. (c.side == "old" and "~" or "") .. c.line
			if c.end_line ~= c.line then
				location = location .. "-" .. c.end_line
			end
		elseif c.side == "old" then
			location = location .. " (old file)"
		end
		local ticks = "`"
		while location:find(ticks, 1, true) do
			ticks = ticks .. "`"
		end
		table.insert(
			out,
			string.format(
				"%d. **[%s]** %s%s%s%s",
				i,
				c.type:upper(),
				ticks,
				location,
				ticks,
				c.stale and " (stale)" or ""
			)
		)
		table.insert(out, "")
		for _, line in ipairs(lines(c.body)) do
			table.insert(out, "   " .. line)
		end
		if c.context and #c.context.lines > 0 then
			local code = table.concat(c.context.lines, "\n")
			local fence = "```"
			while code:find(fence, 1, true) do
				fence = fence .. "`"
			end
			table.insert(out, "")
			table.insert(out, fence .. c.context.language)
			vim.list_extend(out, c.context.lines)
			table.insert(out, fence)
		end
		table.insert(out, "")
	end
	return table.concat(out, "\n")
end
function M.formats()
	return vim.tbl_extend(
		"force",
		{ markdown = M.markdown, json = vim.json.encode },
		require("review.config").get().export.formats
	)
end
function M.generate(session, format)
	format = format or require("review.config").get().export.default
	local formatter = check(M.formats()[format], "Unknown review format: " .. format)
	local snapshot = M.snapshot(session)
	local text = formatter(snapshot)
	check(type(text) == "string", "Review formatter must return a string")
	return text, snapshot
end
function M.deliver(session, format)
	format = format or require("review.config").get().export.default
	local text, snapshot = M.generate(session, format)
	local sinks = require("review.config").get().export.sinks
	if sinks == nil then
		local ok, result = false, nil
		if vim.fn.has("clipboard") == 1 then
			ok, result = pcall(vim.fn.setreg, "+", text)
		end
		if not ok or result == -1 then
			vim.fn.setreg('"', text)
		end
	else
		for _, sink in ipairs(sinks) do
			sink(text, format, snapshot)
		end
	end
	return text
end
function M.preview(session, format)
	format = format or require("review.config").get().export.default
	local text = M.generate(session, format)
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines(text))
	vim.bo[buf].filetype = format == "json" and "json" or "markdown"
	vim.bo[buf].modifiable = false
	vim.bo[buf].bufhidden = "wipe"
	vim.cmd("botright split")
	vim.api.nvim_win_set_buf(0, buf)
	vim.keymap.set("n", "q", "<Cmd>close<CR>", { buffer = buf })
	return buf
end
return M
