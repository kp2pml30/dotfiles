local M = {}
function M.text(session, comment, file, buf)
	if not file then
		for _, candidate in ipairs(session.files) do
			if candidate.repo == comment.repo and candidate.path == comment.path then
				file = candidate
				break
			end
		end
	end
	if comment.side == "new" and comment.target == "worktree" then
		local rendered = file and (file.binary or file.target_mode == "120000" or (file.kind and file.kind ~= "file"))
		if not rendered and buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf) then
			return require("review.buffers").text(buf)
		end
		local text = require("review.buffers").read(session.root .. "/" .. comment.root_path)
		if text ~= nil then
			return text
		end
		if file and file.target == "worktree" then
			return file.target_content
		end
		return
	end
	if file then
		if file._dir then
			require("review.session").load_file(file)
		end
		if comment.side == "old" then
			return file.base_content
		end
		return file.target_content
	end
	for _, repo in ipairs(session.repos) do
		if repo.path == comment.repo and repo.dir then
			local rev = comment.side == "old" and repo.base or repo.target
			if rev == "worktree" then
				return require("review.buffers").read(session.root .. "/" .. comment.root_path)
			end
			if rev then
				local git = require("review.git")
				return git.output(git.location(repo), { "show", rev .. ":" .. comment.path })
			end
		end
	end
end
function M.hash(text, comment)
	if text == nil then
		return
	end
	if comment.line == 0 then
		return
	end
	local lines = vim.split(text:gsub("\r\n", "\n"), "\n", { plain = true })
	if comment.line > #lines or comment.end_line > #lines then
		return
	end
	local selected = {}
	for i = comment.line, comment.end_line do
		selected[#selected + 1] = lines[i]
	end
	return vim.fn.sha256(vim.json.encode(selected))
end
function M.stale(session, comment, file, buf)
	if comment.line == 0 then
		if comment.side == "new" and comment.target == "worktree" then
			local path = session.root .. "/" .. comment.root_path
			local loaded = require("review.buffers").find(path)
			return not (
				vim.uv.fs_lstat(path) or (loaded and vim.api.nvim_buf_is_loaded(loaded) and vim.bo[loaded].modified)
			)
		end
		if not file then
			for _, candidate in ipairs(session.files) do
				if candidate.repo == comment.repo and candidate.path == comment.path then
					file = candidate
					break
				end
			end
		end
		if file then
			local mode = comment.side == "old" and file.base_mode or file.target_mode
			if mode == "000000" then
				return true
			end
		end
		return M.text(session, comment, file) == nil
	end
	if comment.anchor_hash then
		return M.hash(M.text(session, comment, file, buf), comment) ~= comment.anchor_hash
	end
	if file then
		return comment.side == "old" and comment.base ~= file.base
			or (comment.side == "new" and comment.target ~= file.target)
	end
	for _, repo in ipairs(session.repos) do
		if repo.path == comment.repo then
			if comment.side == "new" and comment.target == "worktree" then
				return M.text(session, comment) == nil
			end
			return comment.side == "old" and comment.base ~= repo.base
				or (comment.side == "new" and comment.target ~= repo.target)
		end
	end
	return true
end
return M
