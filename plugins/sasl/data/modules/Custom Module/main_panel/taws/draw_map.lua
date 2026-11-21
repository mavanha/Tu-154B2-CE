-- try to draw map
size = {100, 80}


defineProperty("image_table") -- table of heights
defineProperty("colors") -- table of colors
defineProperty("size_x") -- size of the screen
defineProperty("size_y") -- size of the screen

function draw()
	local drawTable = get(image_table)
	local colorTable = get(colors)
	local x_sz = get(size_x)
	local y_sz = get(size_y)
	local cor_x = 100 / x_sz
	local cor_y = 80 / y_sz

	-- Fill background with color 1 (default black/empty) in a single draw call
	local bg = colorTable[1]
	drawRectangle(0, 0, 100, 80, bg[1], bg[2], bg[3], 1)

	-- Run-length encode consecutive cells of the same color along each column
	for x = 1, x_sz do
		local col = drawTable[x]
		local px = (x - 1) * cor_x
		local y = 1
		while y <= y_sz do
			local c_idx = col[y]
			local y_start = y
			y = y + 1
			while y <= y_sz and col[y] == c_idx do
				y = y + 1
			end
			if c_idx ~= 1 then
				local rgb = colorTable[c_idx]
				drawRectangle(px, (y_start - 1) * cor_y, cor_x, (y - y_start) * cor_y, rgb[1], rgb[2], rgb[3], 1)
			end
		end
	end
end
