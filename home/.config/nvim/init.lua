vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1
vim.o.termguicolors = true
vim.o.wrap = false
vim.o.number = true
vim.o.relativenumber = true
vim.o.list = true
vim.opt.listchars = { tab = "┆ ", space = "·", nbsp = "␣" }
vim.o.tabstop = 2
vim.o.shiftwidth = 2
vim.o.expandtab = false
vim.opt.clipboard:append("unnamedplus")
vim.o.guifont = "FiraCode Nerd Font"
vim.o.completeopt = "menuone,noselect,popup"
vim.o.wildmode = "noselect:lastused,full"
vim.o.wildoptions = "pum,fuzzy"
vim.api.nvim_create_autocmd("CmdlineChanged", {
	pattern = ":",
	callback = function()
		vim.fn.wildtrigger()
	end,
})
for _, k in ipairs { "<Up>", "<Down>" } do
	vim.keymap.set("c", k, function()
		return vim.fn.wildmenumode() == 1 and "<C-e>" .. k or k
	end, { expr = true })
end

vim.keymap.set("n", "<F2>", "<Cmd>w<CR>")
vim.keymap.set("i", "<F2>", "<Cmd>w<CR>")

vim.keymap.set("", "<Home>", function()
	return vim.fn.col(".") == vim.fn.matchend(vim.fn.getline("."), [[^\s*]]) + 1 and "0" or "^"
end, { expr = true })
vim.keymap.set("i", "<Home>", "<C-o><Home>", { remap = true })

vim.keymap.set("x", ">", ">gv")
vim.keymap.set("x", "<", "<gv")

for i = 1, 9 do
	vim.keymap.set("n", "<Space>" .. i, i .. "<C-w><C-w>", { desc = "Window " .. i })
	vim.keymap.set("n", "<Leader>" .. i, "<Cmd>BufferGoto " .. i .. "<CR>", { desc = "Buffer " .. i })
end

vim.keymap.set("n", "<C-Right>", "<Cmd>BufferNext<CR>")
vim.keymap.set("n", "<C-Left>", "<Cmd>BufferPrevious<CR>")
vim.keymap.set("n", "<C-q>", "<Cmd>BufferClose<CR>")

require("nvim-tree").setup {
	sync_root_with_cwd = true,
	update_focused_file = { enable = true },
	renderer = { group_empty = true },
}
vim.keymap.set("", "<F3>", "<Cmd>NvimTreeFindFileToggle<CR>")
vim.api.nvim_create_autocmd("BufEnter", {
	nested = true,
	callback = function()
		if vim.fn.winnr("$") == 1 and vim.bo.filetype == "NvimTree" then
			vim.cmd.quit()
		end
	end,
})

-- in the tree, the node under the cursor; elsewhere, the current buffer
local function copy_path(modifier)
	local path = vim.api.nvim_buf_get_name(0)
	if vim.bo.filetype == "NvimTree" then
		local node = require("nvim-tree.api").tree.get_node_under_cursor()
		path = node and node.absolute_path or ""
	end
	if path == "" then
		vim.notify("No file path here", vim.log.levels.WARN)
		return
	end
	path = vim.fn.fnamemodify(path, modifier)
	vim.fn.setreg("+", path)
	vim.notify("Copied " .. path)
end
vim.api.nvim_create_user_command("CopyRelPath", function()
	copy_path(":.")
end, { desc = "Copy path relative to cwd" })
vim.api.nvim_create_user_command("CopyAbsPath", function()
	copy_path(":p")
end, { desc = "Copy absolute path" })

vim.api.nvim_create_autocmd("BufRead", { command = "DetectIndent" })

if vim.uv.os_uname().release:find("WSL2", 1, true) then
	local paste = {
		"/mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
		"-NoLogo",
		"-NoProfile",
		"-c",
		'[Console]::Out.Write($(Get-Clipboard -Raw).tostring().replace("`r",""))',
	}
	vim.g.clipboard = {
		name = "WslClipboard",
		copy = { ["+"] = "/mnt/c/Windows/system32/clip.exe", ["*"] = "/mnt/c/Windows/system32/clip.exe" },
		paste = { ["+"] = paste, ["*"] = paste },
		cache_enabled = 0,
	}
end

vim.api.nvim_create_autocmd("UIEnter", {
	callback = function()
		if vim.fn.exists(":GuiRenderLigatures") == 2 then
			vim.cmd.GuiRenderLigatures(1)
		end
	end,
})

vim.cmd.colorscheme("tokyonight-night")
require("feline").setup()
require("nvim-autopairs").setup()
require("review").setup()
vim.keymap.set("n", "<Space>rr", "<Cmd>Review<CR>", { desc = "Open" })
vim.keymap.set({ "n", "x" }, "<Space>rn", ":Review note<CR>", { desc = "Note" })
vim.keymap.set("n", "<Space>re", "<Cmd>Review edit<CR>", { desc = "Edit note" })
vim.keymap.set("n", "<Space>rd", "<Cmd>Review delete<CR>", { desc = "Delete note" })
vim.keymap.set("n", "<Space>rx", "<Cmd>Review export<CR>", { desc = "Export" })

local fzf = require("fzf-lua")
fzf.setup()
vim.keymap.set("n", "<Space>ff", fzf.files, { desc = "Files" })
vim.keymap.set("n", "<Space>fg", fzf.live_grep, { desc = "Live grep" })
vim.keymap.set({ "n", "x" }, "<Space>fw", function()
	if vim.fn.mode() == "n" then
		fzf.grep_cword()
	else
		fzf.grep_visual()
	end
end, { desc = "Grep word / selection" })
vim.keymap.set("n", "<Space>fb", fzf.buffers, { desc = "Buffers" })
vim.keymap.set("n", "<Space>fh", fzf.helptags, { desc = "Help" })
vim.keymap.set("n", "<Space>fk", fzf.keymaps, { desc = "Keymaps" })
vim.keymap.set("n", "<Space>fr", fzf.resume, { desc = "Resume" })

local wk = require("which-key")
wk.setup { preset = "classic" }
wk.add {
	{ "<Space>r", group = "Review", mode = { "n", "x" } },
	{ "<Space>l", group = "LSP" },
	{ "<Space>f", group = "Find", mode = { "n", "x" } },
}

vim.api.nvim_create_autocmd("FileType", {
	callback = function(ev)
		if not pcall(vim.treesitter.start, ev.buf) then
			vim.treesitter.stop(ev.buf)
		end
	end,
})

local servers = { "rust_analyzer", "clangd", "basedpyright", "nixd", "ts_ls", "lua_ls", "gopls" }
vim.lsp.enable(vim.tbl_filter(function(name)
	local cmd = (vim.lsp.config[name] or {}).cmd
	return type(cmd) == "function" or (type(cmd) == "table" and vim.fn.executable(cmd[1]) == 1)
end, servers))

vim.api.nvim_create_autocmd("LspAttach", {
	callback = function(ev)
		local client = assert(vim.lsp.get_client_by_id(ev.data.client_id))
		if client:supports_method("textDocument/completion") then
			local provider = client.server_capabilities.completionProvider
			local chars = provider.triggerCharacters or {}
			for c in ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"):gmatch(".") do
				if not vim.list_contains(chars, c) then
					table.insert(chars, c)
				end
			end
			provider.triggerCharacters = chars
			vim.lsp.completion.enable(true, client.id, ev.buf, { autotrigger = true })
		end
		local function map(lhs, fn, desc)
			vim.keymap.set("n", lhs, fn, { buffer = ev.buf, desc = desc })
		end
		map("<Space>ld", vim.lsp.buf.definition, "Definition")
		map("<Space>lt", vim.lsp.buf.type_definition, "Type definition")
		map("<Space>li", vim.lsp.buf.implementation, "Implementation")
		map("<Space>lr", vim.lsp.buf.references, "References")
		map("<Space>ls", fzf.lsp_document_symbols, "Document symbols")
	end,
})

vim.keymap.set("i", "<C-Space>", vim.lsp.completion.get)
vim.keymap.set("i", "<Tab>", function()
	if vim.fn.pumvisible() == 0 then
		return vim.snippet.active { direction = 1 } and "<Cmd>lua vim.snippet.jump(1)<CR>" or "<Tab>"
	end
	return vim.fn.complete_info({ "selected" }).selected == -1 and "<C-n><C-y>" or "<C-y>"
end, { expr = true })
