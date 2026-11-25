local M = {}

function M.render(s)
	if not s.ui or not vim.api.nvim_buf_is_valid(s.ui.panel_buf) then
		return
	end
	local lines, rows, repo = { " Review", "" }, {}, nil
	for index, file in ipairs(s.files) do
		if repo ~= file.repo then
			repo = file.repo
			table.insert(lines, " " .. repo)
		end
		local count = 0
		for _, comment in pairs(s.comments) do
			if comment.repo == file.repo and comment.path == file.path then
				count = count + 1
			end
		end
		local checked = require("review.session").is_reviewed(s, file) and "✓" or " "
		local label = file.root_path or file.path
		if file.kind == "submodule" then
			local function abbreviated(content)
				local sha = (content or ""):match("Subproject commit (%x+)")
				return sha and sha:sub(1, 7) or "∅"
			end
			label = label
				.. " (submodule "
				.. abbreviated(file.base_content)
				.. " → "
				.. abbreviated(file.target_content)
				.. ")"
		end
		table.insert(
			lines,
			string.format(
				"%s[%s] %s %s (%d)",
				index == s.ui.index and ">" or " ",
				checked,
				file.status or "?",
				label,
				count
			)
		)
		rows[#lines] = index
	end
	if #s.files == 0 then
		table.insert(lines, " No changed files")
	end
	for _, warning in ipairs(s.warnings or {}) do
		table.insert(lines, " ! " .. tostring(warning))
	end
	s.ui.rows = rows
	vim.bo[s.ui.panel_buf].modifiable = true
	vim.api.nvim_buf_set_lines(s.ui.panel_buf, 0, -1, false, lines)
	vim.bo[s.ui.panel_buf].modifiable = false
end

return M
