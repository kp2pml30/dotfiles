local M = {}
local tasks = {}

function M.parallel(functions)
	local pending, results = #functions, {}
	local parent, waiting = tasks[coroutine.running()], false
	for index, fn in ipairs(functions) do
		local thread = coroutine.create(fn)
		local function resume(...)
			local ok, value = coroutine.resume(thread, ...)
			if not ok or coroutine.status(thread) == "dead" then
				tasks[thread] = nil
				results[index] = { ok = ok, value = value }
				pending = pending - 1
				if pending == 0 and waiting then
					vim.schedule(function()
						parent(results)
					end)
				end
			end
		end
		tasks[thread] = resume
		resume()
	end
	if pending > 0 and parent then
		waiting = true
		return coroutine.yield()
	end
	while pending > 0 do
		vim.wait(1000, function()
			return pending == 0
		end, 10)
	end
	return results
end

function M.run(dir, args, callback)
	local resume = tasks[coroutine.running()]
	if resume and not callback then
		M.run(dir, args, function(result)
			vim.schedule(function()
				resume(result)
			end)
		end)
		return coroutine.yield()
	end
	local argv
	if type(dir) == "table" then
		argv = { "git", "--git-dir=" .. dir.git_dir, "--work-tree=" .. dir.git_dir, "--no-pager" }
	else
		argv = { "git", "-C", dir, "--no-pager" }
	end
	vim.list_extend(argv, args)
	local process =
		vim.system(argv, { text = false, env = { GIT_OPTIONAL_LOCKS = "0", GIT_TERMINAL_PROMPT = "0" } }, callback)
	if callback then
		return process
	end
	return process:wait()
end

function M.location(repo)
	return repo._git_dir and { git_dir = repo._git_dir } or repo.dir
end

function M.output(dir, args)
	local result = M.run(dir, args)
	if result.code ~= 0 then
		return nil, vim.trim(result.stderr or "")
	end
	return result.stdout or ""
end

function M.resolve(dir, ref)
	local out, err = M.output(dir, { "rev-parse", "--verify", "--end-of-options", ref .. "^{commit}" })
	return out and vim.trim(out), err
end

function M.empty_tree(dir)
	local tree, err = M.output(dir, { "hash-object", "-t", "tree", "--stdin" })
	if not tree then
		error(err, 0)
	end
	return vim.trim(tree)
end

return M
