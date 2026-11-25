if vim.g.loaded_review then
	return
end
vim.g.loaded_review = true
vim.api.nvim_create_user_command("Review", function(opts)
	local ok, err = pcall(require("review").command, opts)
	if not ok then
		vim.notify(tostring(err), vim.log.levels.ERROR, { title = "Review" })
	end
end, {
	nargs = "*",
	range = true,
	complete = function(lead, command)
		return require("review").complete(lead, command)
	end,
	desc = "Review working changes or revisions",
})
