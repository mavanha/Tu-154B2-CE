-- this is main Course System - TKS


local kontur_on = globalPropertyi("tu154b2/custom/b2/kontur_on")

components = {
	return_intensity { visible = false },
	radar_groza {
		position = {0, 0, 2048, 2048},
		visible = function()
			return get(kontur_on) == 0
		end,
	},
	radar_kontur { visible = false },
	radar_test {
		position = {1034, 1270, 666, 513},
	},
}