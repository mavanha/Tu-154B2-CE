defineProperty("R")
defineProperty("G")
defineProperty("B")
defineProperty("alpha_array")
defineProperty("position_x")
defineProperty("position_y")
defineProperty("rad_1")
defineProperty("rad_2")

local color = { 0, 0, 0, 0 }

function draw()
	local alphas = get(alpha_array)
	if not alphas then return end

	local px = get(position_x)
	local py = get(position_y)
	local r1 = get(rad_1)
	local r2 = get(rad_2)
	color[1] = get(R)
	color[2] = get(G)
	color[3] = get(B)

	local i = 1
	local n = #alphas
	while i <= n do
		local a = alphas[i]
		if a and a > 0.001 then
			local start_i = i
			while i < n do
				local next_a = alphas[i + 1]
				if not next_a or math.abs(next_a - a) >= 0.005 then
					break
				end
				i = i + 1
			end
			color[4] = a
			local span = (i - start_i) + 1.2
			drawArc(px, py, r1, r2, -12.5 + start_i, span, color)
		end
		i = i + 1
	end
end
