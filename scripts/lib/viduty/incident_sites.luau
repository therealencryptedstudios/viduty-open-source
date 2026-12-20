local function worker(x: number, y: number, z: number, role: string)
	return { x, y, z, role }
end

-- Positions from scriptlayout/bankfleecadowntown.#mt and bankfleecaoceanbeachsouth.#mt.
return {
	downtown = {
		name = "Fleeca Bank · Downtown", centre = { -723.327, -143.501, 2.799 },
		entrance = { -722.52, -174.445, 2.0 },
		entrance_inside = { -722.52, -172.6, 3.0 },
		briefing = { -727.625, -176.263, 3.2 },
		evidence = { { -723.53, -153.336, 2.799 }, { -725.07, -166.52, 3.11 } },
		cast = {
			worker(-723.255, -150.622, 2.799, "armed"), worker(-726.226, -144.914, 3.064, "hostage"),
			worker(-727.848, -161.675, 3.106, "armed"), worker(-723.219, -156.438, 3.005, "hostage"),
			worker(-724.596, -137.301, 3.006, "flee"), worker(-721.664, -158.159, 3.021, "hostage"),
			worker(-729.418, -166.973, 2.799, "armed"), worker(-727.427, -143.218, 3.106, "hostage"),
			worker(-721.249, -162.241, 2.799, "surrender"), worker(-723.808, -165.563, 3.204, "security"),
			worker(-721.154, -172.179, 2.799, "armed"), worker(-724.892, -172.984, 2.799, "hostage"),
			worker(-730.01, -153.417, 3.021, "surrender"), worker(-725.850, -163.400, 3.106, "flee"),
			worker(-722.25, -146.08, 3.2, "civilian"), worker(-727.306, -156.797, 3.106, "hostage"),
		},
	},
	ocean_beach = {
		name = "Fleeca Bank · Ocean Beach South", centre = { 1722.066, 60.702, 3.402 },
		evidence = { { 1712.663, 58.205, 3.242 }, { 1695.242, 52.401, 3.402 } },
		cast = {
			worker(1716.553, 59.428, 3.362, "armed"), worker(1710.417, 58.442, 3.478, "hostage"),
			worker(1707.54, 60.768, 3.402, "armed"), worker(1705.678, 55.596, 3.402, "hostage"),
			worker(1724.639, 58.543, 3.271, "flee"), worker(1701.141, 56.542, 3.402, "hostage"),
			worker(1704.348, 63.752, 3.242, "armed"), worker(1713.016, 58.175, 3.478, "hostage"),
			worker(1690.706, 56.333, 3.242, "surrender"), worker(1695.324, 59.68, 4.274, "security"),
			worker(1687.829, 51.175, 3.402, "armed"), worker(1682.734, 59.289, 3.402, "hostage"),
			worker(1690.91, 58.78, 3.24, "civilian"), worker(1727.444, 58.485, 4.01, "flee"),
		},
	},
}
