local M = {}
local defaults = {
	readonly = true,
	edit_keys = {
		toggle_readonly = "<localleader>cR",
		next_unreviewed = "<localleader>c]",
		prev_unreviewed = "<localleader>c[",
		help = "<localleader>c?",
		add = "<localleader>cc",
		add_note = "<localleader>cn",
		add_suggestion = "<localleader>cs",
		add_issue = "<localleader>ci",
		add_praise = "<localleader>cp",
		file = "<localleader>cf",
		reviewed = "<localleader>cr",
		delete = "<localleader>cd",
		edit = "<localleader>ce",
	},
	discovery = { max_depth = 3, skip = { ".git", "node_modules", ".cache", ".direnv", "target", "vendor_modules" } },
	comment_types = {
		note = { name = "Note", sign = "●", hl = "DiagnosticInfo" },
		suggestion = { name = "Suggestion", sign = "◆", hl = "DiagnosticHint" },
		issue = { name = "Issue", sign = "!", hl = "DiagnosticError" },
		praise = { name = "Praise", sign = "✓", hl = "DiagnosticOk" },
	},
	keys = {
		toggle_readonly = "R",
		add = "i",
		file = "F",
		edit = "e",
		delete = "d",
		next_comment = "]n",
		prev_comment = "[n",
		next_unreviewed = "<Tab>",
		prev_unreviewed = "<S-Tab>",
		next_file = "]f",
		prev_file = "[f",
		reviewed = "r",
		list = "c",
		export = "C",
		close = "q",
		help = "?",
		popup_submit = "<C-s>",
		popup_cancel = "q",
		popup_cycle = "<Tab>",
	},
	export = { default = "markdown", formats = {}, header = "# Code Review", context = 3 },
}
function M.setup(opts)
	M.options = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
	if opts and opts.export and opts.export.sinks then
		M.options.export.sinks = opts.export.sinks
	end
	return M.options
end
function M.get()
	return M.options or M.setup()
end
return M
