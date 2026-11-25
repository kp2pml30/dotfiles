local check = require("review.errors").check
local M = { namespace = vim.api.nvim_create_namespace("review.comments"), attached = {} }
local function same(c, file, side)
	return c.repo == file.repo
		and c.path == file.path
		and c.side == side
		and (side == "old" or (c.target == "worktree") == (file.target == "worktree"))
end
function M.sync(session, buf)
	local attached = M.attached[buf]
	if not attached or attached.session ~= session or not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	local changed = false
	for _, c in ipairs(session.comments) do
		local id = attached.marks[c.id]
		if id and c.line > 0 then
			local mark = vim.api.nvim_buf_get_extmark_by_id(buf, M.namespace, id, { details = true })
			if #mark > 0 then
				local first = mark[1] + 1
				local last = math.max(first, mark[3].end_row or first)
				changed = changed or c.line ~= first or c.end_line ~= last
				c.line, c.end_line = first, last
			end
		end
	end
	if changed then
		require("review.store").save(session)
	end
	return changed
end
function M.attach(session, buf, file, side)
	if not vim.api.nvim_buf_is_valid(buf) then
		return
	end
	M.sync(session, buf)
	vim.api.nvim_buf_clear_namespace(buf, M.namespace, 0, -1)
	local a = { session = session, file = file, side = side, marks = {} }
	M.attached[buf] = a
	local count = vim.api.nvim_buf_line_count(buf)
	for _, c in ipairs(session.comments) do
		if same(c, file, side) then
			local kind = require("review.config").get().comment_types[c.type] or {}
			local hl = kind.hl or "DiagnosticInfo"
			local stale = require("review.anchor").stale(session, c, file, buf)
			local box = { { { "┌ " .. (kind.name or c.type) .. (stale and " (stale)" or ""), hl } } }
			for _, line in ipairs(vim.split(c.body, "\n", { plain = true })) do
				table.insert(box, { { "│ " .. line, hl } })
			end
			table.insert(box, { { "└", hl } })
			local row = math.min(math.max(c.line, 1), count) - 1
			local mark = vim.api.nvim_buf_set_extmark(buf, M.namespace, row, 0, {
				end_row = math.min(math.max(c.end_line, row + 1), count),
				end_col = 0,
				right_gravity = true,
				end_right_gravity = false,
				sign_text = kind.sign or "●",
				sign_hl_group = hl,
				line_hl_group = "CursorLine",
				virt_lines = box,
			})
			if
				c.side == "new"
				and c.target == "worktree"
				and not file.binary
				and file.kind ~= "submodule"
				and file.kind ~= "unavailable"
			then
				a.marks[c.id] = mark
			end
		end
	end
	if not M.group then
		M.group = vim.api.nvim_create_augroup("ReviewCommentTracking", { clear = true })
		vim.api.nvim_create_autocmd("BufWritePost", {
			group = M.group,
			callback = function(ev)
				local entry = M.attached[ev.buf]
				if entry then
					M.sync(entry.session, ev.buf)
				end
			end,
		})
		vim.api.nvim_create_autocmd("BufWipeout", {
			group = M.group,
			callback = function(ev)
				M.attached[ev.buf] = nil
			end,
		})
	end
end
function M.detach_buffer(session, buf)
	local attached = M.attached[buf]
	if not attached or attached.session ~= session then
		return
	end
	M.sync(session, buf)
	if vim.api.nvim_buf_is_valid(buf) then
		vim.api.nvim_buf_clear_namespace(buf, M.namespace, 0, -1)
	end
	M.attached[buf] = nil
end
function M.detach(session)
	for buf in pairs(M.attached) do
		M.detach_buffer(session, buf)
	end
end
function M.refresh(session)
	for buf, a in pairs(M.attached) do
		if a.session == session then
			M.attach(session, buf, a.file, a.side)
		end
	end
end
function M.add(session, file, opts)
	opts = opts or {}
	local line = opts.line or 1
	check(
		line == 0 or (not file.binary and (file.kind == nil or file.kind == "file")),
		"This entry only supports file comments"
	)
	check(type(opts.body) == "string" and opts.body:match("%S"), "Empty comment")
	local c = {
		id = tostring(vim.uv.hrtime()),
		repo = file.repo,
		path = file.path,
		root_path = file.root_path,
		side = opts.side or "new",
		line = line,
		end_line = opts.end_line or line,
		type = opts.type or "note",
		body = opts.body,
		created = os.date("!%Y-%m-%dT%H:%M:%SZ"),
		base = file.base,
		target = file.target,
	}
	check(c.line >= 0 and c.end_line >= c.line, "Invalid comment range")
	check(c.side == "old" or c.side == "new", "Invalid comment side")
	check(require("review.config").get().comment_types[c.type], "Unknown comment type")
	local anchor = require("review.anchor")
	local text = anchor.text(session, c, file, opts.buf)
	check(c.line == 0 or not (text and text:find("\0", 1, true)), "This entry only supports file comments")
	c.anchor_hash = anchor.hash(text, c)
	table.insert(session.comments, c)
	require("review.store").save(session)
	if opts.buf then
		M.attach(session, opts.buf, file, c.side)
	end
	M.refresh(session)
	return c
end
function M.update(session, id, opts)
	for _, c in ipairs(session.comments) do
		if c.id == id then
			if (opts.body == nil or opts.body == c.body) and (opts.type == nil or opts.type == c.type) then
				return c
			end
			if opts.body then
				check(opts.body:match("%S"), "Empty comment")
				c.body = opts.body
			end
			if opts.type then
				check(require("review.config").get().comment_types[opts.type], "Unknown comment type")
				c.type = opts.type
			end
			require("review.store").save(session)
			M.refresh(session)
			return c
		end
	end
end
function M.delete(session, id)
	for i, c in ipairs(session.comments) do
		if c.id == id then
			table.remove(session.comments, i)
			require("review.store").save(session)
			M.refresh(session)
			return
		end
	end
end
function M.at(session, file, side, line)
	for _, c in ipairs(session.comments) do
		if same(c, file, side) then
			local first, last = c.line, c.end_line
			for buf, a in pairs(M.attached) do
				local id = a.session == session and a.marks[c.id]
				if id and first > 0 and vim.api.nvim_buf_is_valid(buf) then
					local mark = vim.api.nvim_buf_get_extmark_by_id(buf, M.namespace, id, { details = true })
					if #mark > 0 then
						first, last = mark[1] + 1, math.max(mark[1] + 1, mark[3].end_row or 0)
					end
				end
			end
			if first == 0 or (first <= line and last >= line) then
				return c
			end
		end
	end
end
function M.list(session)
	local items = {}
	for _, c in ipairs(session.comments) do
		table.insert(items, {
			filename = session.root .. "/" .. c.root_path,
			lnum = math.max(c.line, 1),
			text = "[" .. c.type .. "] " .. (c.side == "old" and "~ " or "") .. c.body,
			user_data = { review_id = c.id, side = c.side },
		})
	end
	vim.fn.setqflist({}, " ", { title = "Review comments", items = items })
	return items
end
return M
