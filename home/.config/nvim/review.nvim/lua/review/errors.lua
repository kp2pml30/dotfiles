local M = {}
function M.check(value, message)
	if not value then
		error(message or "Review operation failed", 0)
	end
	return value
end
return M
