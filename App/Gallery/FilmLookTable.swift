/// Vzhledy filmů a materiálů. Jsou vlastní: křivka světla, zabarvení i sytost každé barvy
/// jsou u filmů dopočítané podle skutečných políček daného filmu proti průměru všech ostatních.
extension FilmLook {
    static let all: [FilmLook] = modern() + nineties() + classic() + materials() + youtube()

    private static func modern() -> [FilmLook] {
        var list: [FilmLook] = []
        list.append(FilmLook(.modern, "Blockbuster", exposure: 0.312, contrast: 0.713, toe: 0.35, shoulder: 0.15, black: 0.012, white: 0.97,
                 balance: (0, 0), density: 0.12, richness: [1.387, 1.493, 1.379, 0.637, 1.382, 1.255, 0.75],
                 turn: [11.8, 2.8, -13.3, 5, 1.5, -22.7, 0],
                 shadows: (-0.058, 0.018), lights: (0.05, 0)))
        list.append(FilmLook(.modern, "Matrix", exposure: 0.098, contrast: 0.782, toe: 0.251, shoulder: 0.101, black: 0.005, white: 0.965,
                 balance: (0.078, -0.332), density: 0.061, richness: [1.07, 0.958, 0.851, 1.232, 0.991, 0.858, 1.54],
                 turn: [-6.206, -5, 16, 5.374, -16, 7.388, -2.421],
                 shadows: (-0.089, 0.045), lights: (0.024, 0.016)))
        list.append(FilmLook(.modern, "Blade Runner 2049", exposure: -0.063, contrast: 0.657, toe: 0.25, shoulder: 0.113, black: 0.007, white: 0.965,
                 balance: (-0.368, 0.11), density: 0.128, richness: [0.986, 1.564, 1.605, 1.693, 1.153, 1.972, 1.972],
                 turn: [0.063, 5, -0.045, 0.923, -8.403, 16, -5.714],
                 shadows: (0.023, 0.002), lights: (0.043, -0.003)))
        list.append(FilmLook(.modern, "Vegas 2049", exposure: 0.1, contrast: 0.555, toe: 0.323, shoulder: 0.387, black: 0.008, white: 0.965,
                 balance: (0.369, -0.419), density: 0.096, richness: [1.082, 1.317, 1.59, 1.322, 1.477, 1.322, 1.322],
                 turn: [-9, -3.654, -12.092, 12.81, -16, 0, 0],
                 shadows: (0.127, -0.037), lights: (0.132, 0.042)))
        list.append(FilmLook(.modern, "Mad Max", exposure: 0.489, contrast: 0.747, toe: 0.227, shoulder: 0.1, black: 0.013, white: 0.965,
                 balance: (0.397, -0.244), density: 0.122, richness: [1.459, 1.714, 1.994, 1.163, 2.169, 2.169, 1.249],
                 turn: [2.747, 2.076, -8.469, -0.176, 4.214, -1.382, -12.28],
                 shadows: (-0.027, 0.016), lights: (0.076, -0.048)))
        list.append(FilmLook(.modern, "Duna", exposure: 0.192, contrast: 0.714, toe: 0.241, shoulder: 0.075, black: 0.008, white: 0.965,
                 balance: (0.055, -0.034), density: 0.117, richness: [1.377, 1.552, 1.835, 1.723, 1.471, 0.612, 1.512],
                 turn: [3.933, 0.984, -8.036, -3.425, 9.48, -4.405, 0],
                 shadows: (-0.008, 0.002), lights: (0.055, 0.002)))
        list.append(FilmLook(.modern, "Joker", exposure: -0.072, contrast: 0.714, toe: 0.223, shoulder: 0.103, black: 0.009, white: 0.965,
                 balance: (0.017, -0.125), density: 0.111, richness: [1.463, 1.375, 1.081, 1.475, 1.455, 1.36, 1.666],
                 turn: [-2.842, -4.05, -2.595, 4.978, -4.265, 4.702, 2.027],
                 shadows: (-0.024, -0.005), lights: (0.043, 0.053)))
        list.append(FilmLook(.modern, "The Batman", exposure: -0.429, contrast: 0.633, toe: 0.43, shoulder: 0.465, black: 0.014, white: 0.965,
                 balance: (0.033, -0.061), density: 0.11, richness: [1.972, 1.564, 1.972, 0.924, 1.193, 1.257, 1.45],
                 turn: [0, 1.154, -9.535, -0.18, 6.375, -2.089, 10.951],
                 shadows: (0.015, -0.001), lights: (-0.017, -0.018)))
        list.append(FilmLook(.modern, "Temný rytíř", exposure: -0.233, contrast: 0.802, toe: 0.251, shoulder: 0.1, black: 0.002, white: 0.965,
                 balance: (0.122, 0.026), density: 0.078, richness: [1.573, 1.477, 1.157, 1.101, 1.107, 1.923, 1.129],
                 turn: [1.974, -0.796, -1.371, 3.412, -12.916, 1.243, -8.949],
                 shadows: (-0.005, 0.01), lights: (-0.071, -0.002)))
        list.append(FilmLook(.modern, "Oppenheimer", exposure: 0.232, contrast: 0.784, toe: 0.221, shoulder: 0, black: 0.012, white: 0.965,
                 balance: (0, -0.097), density: 0.102, richness: [1.81, 1.564, 1.341, 1.396, 1.353, 0.671, 1.375],
                 turn: [1.911, -0.416, -0.176, 0.926, -6.151, -2.705, 0],
                 shadows: (-0.013, -0.004), lights: (0.069, 0.024)))
        list.append(FilmLook(.modern, "Interstellar", exposure: 0.285, contrast: 0.758, toe: 0.255, shoulder: 0.068, black: 0.007, white: 0.965,
                 balance: (0.012, 0.084), density: 0.082, richness: [1.069, 1.095, 1.318, 1.526, 1.103, 0.732, 1.153],
                 turn: [0.051, 0.765, 3.984, -8.655, 0.538, -0.245, -0.263],
                 shadows: (-0.019, 0.005), lights: (0.035, 0.016)))
        list.append(FilmLook(.modern, "Skyfall", exposure: 0.32, contrast: 0.731, toe: 0.218, shoulder: 0.068, black: 0.008, white: 0.965,
                 balance: (-0.001, -0.063), density: 0.114, richness: [1.972, 1.564, 1.161, 1.112, 1.474, 1.972, 1.485],
                 turn: [2.799, -0.024, -4.889, -8.124, 4.268, 0.629, 3.121],
                 shadows: (-0.002, -0.004), lights: (0.077, 0.003)))
        list.append(FilmLook(.modern, "Sicario", exposure: 0.026, contrast: 0.611, toe: 0.561, shoulder: 0.467, black: 0.003, white: 0.965,
                 balance: (-0.114, -0.091), density: 0.1, richness: [1.361, 1.564, 1.477, 1.358, 1.367, 0.718, 1.364],
                 turn: [4.625, 3.439, -4.225, -4.215, 8.126, -1.373, 0],
                 shadows: (-0.003, -0.005), lights: (0.045, 0.011)))
        list.append(FilmLook(.modern, "Revenant", exposure: -0.083, contrast: 0.673, toe: 0.36, shoulder: 0.405, black: 0.003, white: 0.965,
                 balance: (0.024, 0.253), density: 0.071, richness: [1.32, 1.282, 0.978, 0.814, 0.688, 0.566, 0.891],
                 turn: [4.77, 5, -8.347, -6.274, 7.24, -3.226, 7.692],
                 shadows: (-0.081, 0.03), lights: (-0.064, 0)))
        list.append(FilmLook(.modern, "Top Gun Maverick", exposure: 0.479, contrast: 0.692, toe: 0.215, shoulder: 0.1, black: 0.009, white: 0.965,
                 balance: (-0.054, -0.349), density: 0.089, richness: [1.256, 1.109, 1.27, 1.102, 1.764, 1.585, 1.166],
                 turn: [-1.563, 1.435, -1.751, -8.05, 7.849, -2.396, 3.047],
                 shadows: (0.015, -0.023), lights: (0.042, 0.011)))
        list.append(FilmLook(.modern, "Tahle země není pro starý", exposure: 0.459, contrast: 0.798, toe: 0.39, shoulder: 0.31, black: 0.006, white: 0.965,
                 balance: (-0.309, -0.369), density: 0.07, richness: [1.026, 1.01, 1.026, 1.079, 1.523, 1.459, 1.344],
                 turn: [1.78, 2.17, -6.818, -1.401, -1.552, -0.671, -0.156],
                 shadows: (0.054, -0.045), lights: (0.069, 0.016)))
        list.append(FilmLook(.modern, "Drive", exposure: 0.088, contrast: 0.841, toe: 0.235, shoulder: 0.013, black: 0.002, white: 0.965,
                 balance: (0.052, -0.122), density: 0.087, richness: [1.315, 1.238, 1.241, 1.101, 1.353, 0.733, 1.113],
                 turn: [0.17, -2.027, -9.297, 6.599, -5.538, 6.906, 8.225],
                 shadows: (-0.024, -0.006), lights: (0.106, 0.017)))
        list.append(FilmLook(.modern, "Slídil", exposure: -0.419, contrast: 0.696, toe: 0.328, shoulder: 0.296, black: 0.005, white: 0.965,
                 balance: (-0.165, -0.053), density: 0.109, richness: [1.441, 1.37, 1.418, 1.362, 1.495, 1.829, 1.972],
                 turn: [-0.345, -2.182, 4.225, 3.475, -8.56, 12.553, -11.77],
                 shadows: (0.04, -0.017), lights: (-0.101, 0.036)))
        list.append(FilmLook(.modern, "La La Land", exposure: -0.051, contrast: 0.709, toe: 0.322, shoulder: 0.272, black: 0.006, white: 0.965,
                 balance: (0.112, 0.246), density: 0.18, richness: [1.972, 1.564, 1.972, 1.972, 1.845, 1.91, 1.972],
                 turn: [-1.041, -3.357, 2.108, 6.778, -9.349, 8.456, -9.735],
                 shadows: (0, 0.008), lights: (-0.016, 0.046)))
        list.append(FilmLook(.modern, "John Wick", exposure: -0.438, contrast: 0.665, toe: 0.31, shoulder: 0.369, black: 0.007, white: 0.965,
                 balance: (-0.006, 0.322), density: 0.101, richness: [1.538, 1.462, 1.36, 1.367, 1.226, 0.928, 1.972],
                 turn: [2.237, 3.205, 6.751, -3.051, -5.046, -1.082, -5.237],
                 shadows: (-0.057, 0.018), lights: (0.093, 0.073)))
        list.append(FilmLook(.modern, "John Wick neon", exposure: -0.427, contrast: 0.725, toe: 0.284, shoulder: 0.261, black: 0.006, white: 0.965,
                 balance: (0.263, 0.175), density: 0.18, richness: [1.972, 1.564, 1.972, 1.972, 1.972, 1.902, 1.972],
                 turn: [0, -0.087, 6.88, -16, 1.095, 2.319, 0],
                 shadows: (0.019, -0.023), lights: (-0.004, 0.018)))
        list.append(FilmLook(.modern, "Parazit", exposure: -0.071, contrast: 0.672, toe: 0.233, shoulder: 0.159, black: 0.01, white: 0.965,
                 balance: (0.037, -0.178), density: 0.104, richness: [1.394, 1.386, 1.643, 1.972, 1.315, 1.142, 1.594],
                 turn: [-2.685, -2.776, 4.182, 3.744, -7.511, -1.521, 2.729],
                 shadows: (0.063, -0.013), lights: (-0.06, 0.04)))
        list.append(FilmLook(.modern, "Moonlight", exposure: 0.392, contrast: 0.7, toe: 0.249, shoulder: 0.188, black: 0.01, white: 0.965,
                 balance: (-0.218, -0.122), density: 0.1, richness: [1.222, 1.171, 1.36, 1.941, 1.782, 0.938, 1.484],
                 turn: [0.307, 0.024, 0.771, -6.925, 6.825, 0, 4.573],
                 shadows: (0.02, -0.028), lights: (0.043, 0.017)))
        list.append(FilmLook(.modern, "Amélie", exposure: 0.274, contrast: 0.649, toe: 0.262, shoulder: 0.1, black: 0.002, white: 0.965,
                 balance: (0.219, -0.349), density: 0.153, richness: [1.693, 1.564, 1.437, 1.834, 1.822, 1.972, 1.972],
                 turn: [-8.448, -3.943, 1.002, 16, -16, 15.999, -6.454],
                 shadows: (0.017, 0.031), lights: (0.136, 0.016)))
        list.append(FilmLook(.modern, "Stvořeni pro lásku", exposure: -0.45, contrast: 0.561, toe: 0.704, shoulder: 0.443, black: 0.002, white: 0.965,
                 balance: (0.22, -0.03), density: 0.1, richness: [1.36, 1.347, 1.287, 1.624, 1.286, 1.972, 1.972],
                 turn: [-5.395, -5, 2.565, 9.335, -10.829, 2.436, 2.477],
                 shadows: (-0.003, -0.002), lights: (-0.002, 0.005)))
        list.append(FilmLook(.modern, "Ztraceno v překladu", exposure: -0.435, contrast: 0.577, toe: 0.401, shoulder: 0.434, black: 0.003, white: 0.965,
                 balance: (0.093, 0.265), density: 0.073, richness: [1.018, 1.085, 1.109, 1.447, 1.022, 1.22, 1.126],
                 turn: [1.773, 3.218, 5.115, -8.916, 3.777, -1.047, -4.081],
                 shadows: (-0.008, 0.02), lights: (-0.128, 0.003)))
        list.append(FilmLook(.modern, "Grandhotel Budapešť", exposure: 0.433, contrast: 0.64, toe: 0.16, shoulder: -0.035, black: 0.013, white: 0.965,
                 balance: (0.177, -0.02), density: 0.116, richness: [1.499, 1.564, 1.521, 1.073, 1.972, 1.031, 1.497],
                 turn: [0.595, 1.372, -7.451, -7.021, 2.031, 9.307, -0.988],
                 shadows: (0.015, -0.012), lights: (0.039, -0.035)))
        list.append(FilmLook(.modern, "Barbie", exposure: 0.497, contrast: 0.559, toe: 0.056, shoulder: -0.219, black: 0.03, white: 0.965,
                 balance: (0.164, 0.012), density: 0.158, richness: [1.514, 1.35, 1.572, 1.957, 1.972, 1.866, 1.972],
                 turn: [-2.305, 1.032, 3.35, 0.391, -5.294, 13.936, 2.932],
                 shadows: (0.027, -0.034), lights: (-0.028, 0.019)))
        list.append(FilmLook(.modern, "Ona", exposure: 0.428, contrast: 0.637, toe: 0.213, shoulder: 0.181, black: 0.016, white: 0.965,
                 balance: (0.11, -0.323), density: 0.059, richness: [0.976, 0.887, 0.885, 1.137, 1.344, 0.612, 1.2],
                 turn: [-1.1, 1.159, -5.115, 0.34, 1.536, 7.985, 7.189],
                 shadows: (0.013, -0.014), lights: (0.085, 0.002)))
        list.append(FilmLook(.modern, "300", exposure: 0.272, contrast: 0.955, toe: 0.392, shoulder: 0.184, black: 0.002, white: 0.965,
                 balance: (0.105, -0.286), density: 0.07, richness: [0.63, 0.625, 0.641, 0.51, 1.002, 0.41, 0.628],
                 turn: [-0.056, 4.492, -4.904, -16, 7.327, -1.436, 0],
                 shadows: (-0.004, -0.007), lights: (0.138, 0.005)))
        list.append(FilmLook(.modern, "Sin City", exposure: -0.135, contrast: 0.995, toe: 0.243, shoulder: -0.176, black: 0.002, white: 0.965,
                 balance: (0, 0), density: 0, richness: [0, 0, 0, 0, 0, 0, 0],
                 turn: [0, 0, 0, 0, 0, 0, 0],
                 shadows: (0, 0), lights: (0, 0)))
        return list
    }

    private static func nineties() -> [FilmLook] {
        var list: [FilmLook] = []
        list.append(FilmLook(.nineties, "Blade Runner 1982", exposure: -0.41, contrast: 0.722, toe: 0.328, shoulder: 0.262, black: 0.003, white: 0.965,
                 balance: (-0.191, 0.22), density: 0.091, richness: [1.499, 1.564, 1.631, 1.278, 1.022, 1.082, 1.064],
                 turn: [4.728, 5, -6.162, 11.066, -2.171, -0.157, -4.679],
                 shadows: (-0.075, 0.013), lights: (0.037, 0.021)))
        list.append(FilmLook(.nineties, "Osvícení", exposure: 0.01, contrast: 0.612, toe: 0.176, shoulder: 0.081, black: 0.011, white: 0.965,
                 balance: (0.235, -0.122), density: 0.089, richness: [1.334, 1.135, 1.081, 1.26, 1.417, 1.446, 1.18],
                 turn: [-1.622, -0.268, -0.883, 4.945, -6.373, -1.814, 5.486],
                 shadows: (0.019, -0.003), lights: (-0.041, 0.002)))
        list.append(FilmLook(.nineties, "Návrat do budoucnosti", exposure: -0.127, contrast: 0.61, toe: 0.388, shoulder: 0.416, black: 0.003, white: 0.965,
                 balance: (0.098, -0.003), density: 0.082, richness: [1.203, 1.112, 1.191, 1.29, 1.09, 1.489, 1.19],
                 turn: [-2.84, -4.385, 1.462, 1.636, 0.404, 0.544, -2.1],
                 shadows: (0.021, -0.013), lights: (-0.036, -0.001)))
        list.append(FilmLook(.nineties, "Jurský park", exposure: -0.31, contrast: 0.625, toe: 0.255, shoulder: 0.349, black: 0.01, white: 0.965,
                 balance: (0.118, 0.048), density: 0.101, richness: [1.32, 1.337, 1.365, 1.761, 1.507, 0.917, 1.371],
                 turn: [-1.472, -4.318, 3.955, -2.966, 7.808, 0.237, 6.873],
                 shadows: (-0.007, -0.001), lights: (0.078, 0.001)))
        list.append(FilmLook(.nineties, "Pulp Fiction", exposure: -0.075, contrast: 0.627, toe: 0.284, shoulder: 0.227, black: 0.005, white: 0.965,
                 balance: (0.377, -0.23), density: 0.074, richness: [1.198, 1.087, 0.982, 1.046, 1.116, 1.857, 1.166],
                 turn: [-3.442, -1.739, 0.264, 0.158, -4.466, -3.302, 5.255],
                 shadows: (0.032, -0.007), lights: (-0.043, 0.015)))
        list.append(FilmLook(.nineties, "Sedm", exposure: -0.146, contrast: 0.725, toe: 0.25, shoulder: 0.177, black: 0.002, white: 0.965,
                 balance: (-0.029, -0.144), density: 0.112, richness: [1.541, 0.912, 1.178, 1.109, 0.892, 1.578, 1.578],
                 turn: [-6.03, 5, 2.559, -16, 3.842, 7.518, -16],
                 shadows: (0.024, 0.002), lights: (-0.03, 0)))
        list.append(FilmLook(.nineties, "Titanic", exposure: 0.186, contrast: 0.74, toe: 0.211, shoulder: 0.013, black: 0.006, white: 0.965,
                 balance: (0.039, -0.189), density: 0.129, richness: [1.932, 1.564, 1.615, 0.947, 1.825, 1.391, 1.286],
                 turn: [3.477, 0.717, -6.681, -1.377, 4.112, -2.637, -1.348],
                 shadows: (0, -0.009), lights: (-0.002, 0.031)))
        list.append(FilmLook(.nineties, "Vojín Ryan", exposure: 0.491, contrast: 0.762, toe: 0.042, shoulder: -0.266, black: 0.016, white: 0.965,
                 balance: (-0.121, 0.004), density: 0.077, richness: [0.627, 0.698, 0.884, 1.223, 0.711, 0.412, 0.732],
                 turn: [-0.694, 2.058, 4.71, -10.462, 9.516, -1.23, 2.399],
                 shadows: (0.007, 0.002), lights: (-0.03, -0.003)))
        list.append(FilmLook(.nineties, "Klub rváčů", exposure: -0.154, contrast: 0.732, toe: 0.344, shoulder: 0.309, black: 0.003, white: 0.965,
                 balance: (-0.172, -0.052), density: 0.078, richness: [1.103, 1.119, 1.153, 1.972, 1.67, 0.995, 1.349],
                 turn: [1.844, 0.308, 0.045, 2.855, 1.379, 2.362, -7.497],
                 shadows: (0.028, -0.007), lights: (-0.044, 0.001)))
        list.append(FilmLook(.nineties, "80. léta neon", exposure: 0.312, contrast: 0.69, toe: 0.35, shoulder: 0.1, black: 0.02, white: 0.97,
                 balance: (0.02, 0.1), density: 0.1, richness: [1.51, 1.512, 1.437, 1.35, 1.492, 1.534, 1.35],
                 turn: [-0.8, -3, -5.6, 0, 4.9, -1.2, 0],
                 shadows: (-0.04, -0.03), lights: (0.03, -0.016)))
        list.append(FilmLook(.nineties, "90. léta", exposure: 0.264, contrast: 0.621, toe: 0.2, shoulder: 0.2, black: 0.03, white: 0.95,
                 balance: (-0.02, -0.02), density: 0.1, richness: [1.127, 1.147, 1.134, 1.05, 1.15, 1.042, 1.05],
                 turn: [2.4, 1.1, -1.6, 0, -4.6, -7.3, 0],
                 shadows: (-0.012, 0.014), lights: (0.014, 0.01)))
        return list
    }

    private static func classic() -> [FilmLook] {
        var list: [FilmLook] = []
        list.append(FilmLook(.classic, "Technicolor", exposure: 0.252, contrast: 0.649, toe: 0.317, shoulder: 0.225, black: 0.012, white: 0.965,
                 balance: (0.196, -0.093), density: 0.129, richness: [1.759, 1.674, 2.186, 2.164, 1.702, 1.907, 2.327],
                 turn: [-5.306, -4.629, 6.044, 2.408, -16, 4.099, -1.731],
                 shadows: (0.007, -0.003), lights: (0.003, -0.004)))
        list.append(FilmLook(.classic, "Western", exposure: 0.467, contrast: 0.657, toe: 0.215, shoulder: 0.042, black: 0.007, white: 0.965,
                 balance: (0.075, 0.214), density: 0.064, richness: [0.961, 0.964, 1.02, 1.074, 1.034, 1.448, 0.99],
                 turn: [0.245, -1.909, 1.789, -5.899, 0.137, -1.896, -6.873],
                 shadows: (0.08, 0.006), lights: (-0.136, 0.014)))
        list.append(FilmLook(.classic, "2001", exposure: 0.371, contrast: 0.74, toe: 0.43, shoulder: 0.222, black: 0.002, white: 0.965,
                 balance: (0.109, -0.001), density: 0.117, richness: [1.972, 1.564, 1.459, 1.52, 1.515, 1.482, 1.383],
                 turn: [-3.895, -5, 2.734, -0.158, 3.086, -0.458, 2.434],
                 shadows: (0.03, -0.014), lights: (-0.073, 0.035)))
        list.append(FilmLook(.classic, "Kmotr", exposure: -0.204, contrast: 0.666, toe: 0.449, shoulder: 0.301, black: 0.002, white: 0.965,
                 balance: (0.287, -0.182), density: 0.069, richness: [0.941, 1.068, 1.174, 1.345, 1.108, 0.986, 0.851],
                 turn: [0.334, -1.855, -6.56, 7.04, -0.137, -2.944, 2.89],
                 shadows: (0.002, -0.006), lights: (0.089, 0.006)))
        list.append(FilmLook(.classic, "Taxikář", exposure: -0.426, contrast: 0.611, toe: 0.483, shoulder: 0.458, black: 0.006, white: 0.965,
                 balance: (0.16, -0.095), density: 0.087, richness: [1.246, 1.283, 1.031, 1.299, 1.03, 1.241, 1.054],
                 turn: [0.77, -3.753, 6.3, -3.185, -6.388, 0.214, 3.937],
                 shadows: (0.004, 0.002), lights: (-0.076, -0.024)))
        list.append(FilmLook(.classic, "Hvězdné války 1977", exposure: -0.316, contrast: 0.695, toe: 0.381, shoulder: 0.256, black: 0.003, white: 0.965,
                 balance: (0.131, 0.047), density: 0.105, richness: [1.407, 1.4, 1.393, 1.761, 1.242, 1.535, 1.861],
                 turn: [0.142, 1.671, -1.268, 2.588, -4.366, 5.917, -10.276],
                 shadows: (0.008, 0.001), lights: (-0.126, -0.011)))
        list.append(FilmLook(.classic, "Vetřelec", exposure: -0.154, contrast: 0.771, toe: 0.364, shoulder: 0.187, black: 0.002, white: 0.965,
                 balance: (-0.102, 0.125), density: 0.091, richness: [1.496, 1.481, 1.273, 1.012, 1.055, 1.692, 1.133],
                 turn: [-0.559, 1.267, -3.101, -13.78, 6.262, -0.429, 0.172],
                 shadows: (0.014, 0), lights: (-0.033, -0.013)))
        list.append(FilmLook(.classic, "Apokalypsa", exposure: 0.107, contrast: 0.669, toe: 0.349, shoulder: 0.213, black: 0.005, white: 0.965,
                 balance: (0.239, -0.483), density: 0.085, richness: [1.21, 1.228, 1.218, 1.511, 1.667, 1.024, 1.126],
                 turn: [-2.558, -2.852, 1.623, 3.22, -6.498, 1.813, 1.837],
                 shadows: (-0.007, -0.005), lights: (0.089, 0.003)))
        list.append(FilmLook(.classic, "70. léta", exposure: 0.3, contrast: 0.42, toe: 0, shoulder: 0.25, black: 0.06, white: 0.91,
                 balance: (0.14, -0.16), density: 0.1, richness: [1.113, 1.147, 1.113, 0.807, 0.856, 0.742, 0.95],
                 turn: [4.1, 1.2, -4.1, -8, -11.9, -1.2, 0],
                 shadows: (0.022, 0.006), lights: (0.046, 0.004)))
        list.append(FilmLook(.classic, "Domácí Super 8", exposure: 0.382, contrast: 0.575, toe: 0.1, shoulder: 0.05, black: 0.048, white: 0.94,
                 balance: (0.18, -0.2), density: 0.14, richness: [1.453, 1.448, 1.361, 0.85, 0.952, 0.826, 1],
                 turn: [9.1, 0.6, -9, 0, -10.4, -3.6, 0],
                 shadows: (0.02, -0.004), lights: (0.056, 0.002)))
        list.append(FilmLook(.classic, "Vybledlý tisk", exposure: 0.3, contrast: 0.4, toe: 0, shoulder: 0.2, black: 0.08, white: 0.9,
                 balance: (0.16, -0.06), density: 0.04, richness: [0.952, 0.959, 0.897, 0.8, 0.676, 0.617, 0.8],
                 turn: [-0.2, -3.6, -7.9, 0, -10.9, 3, 0],
                 shadows: (0.034, -0.016), lights: (0.034, -0.004)))
        list.append(FilmLook(.classic, "Film noir", exposure: -0.138, contrast: 0.88, toe: 0.312, shoulder: 0.311, black: 0.012, white: 0.965,
                 balance: (0, 0), density: 0, richness: [0, 0, 0, 0, 0, 0, 0],
                 turn: [0, 0, 0, 0, 0, 0, 0],
                 shadows: (0, 0), lights: (0, 0)))
        list.append(FilmLook(.classic, "Němý film", exposure: 0.332, contrast: 0.644, toe: 0.1, shoulder: 0, black: 0.04, white: 0.92,
                 balance: (0, 0), density: 0, richness: [0, 0, 0, 0, 0, 0, 0],
                 turn: [0, 0, 0, 0, 0, 0, 0],
                 shadows: (0.02, 0.002), lights: (0.034, 0.004)))
        list.append(FilmLook(.classic, "Sépie", exposure: 0.248, contrast: 0.621, toe: 0.15, shoulder: 0.1, black: 0.036, white: 0.93,
                 balance: (0, 0), density: 0, richness: [0, 0, 0, 0, 0, 0, 0],
                 turn: [0, 0, 0, 0, 0, 0, 0],
                 shadows: (0.08, 0.004), lights: (0.11, 0.006)))
        return list
    }

    private static func materials() -> [FilmLook] {
        var list: [FilmLook] = []
        list.append(FilmLook(.materials, "Kinokopie", exposure: 0.312, contrast: 0.69, toe: 0.35, shoulder: 0.15, black: 0.018, white: 0.95,
                 balance: (0, 0), density: 0.16, richness: [1.349, 1.275, 1.232, 0.85, 1.082, 1.055, 1],
                 turn: [7.6, 2, -4.8, 6, -3.2, -9.7, 0],
                 shadows: (-0.02, 0.005), lights: (0.028, 0.002)))
        list.append(FilmLook(.materials, "Teplý Kodak", exposure: 0.28, contrast: 0.609, toe: 0.25, shoulder: 0.2, black: 0.022, white: 0.96,
                 balance: (0.1, -0.12), density: 0.12, richness: [1.412, 1.373, 1.319, 0.85, 1.005, 0.876, 1],
                 turn: [10.4, 2.8, -5.9, -6, -5.7, -9.7, 0],
                 shadows: (-0.004, 0), lights: (0.038, 0.004)))
        list.append(FilmLook(.materials, "Portra", exposure: 0.416, contrast: 0.529, toe: 0.05, shoulder: 0.3, black: 0.034, white: 0.97,
                 balance: (0.07, -0.08), density: 0.06, richness: [1.084, 1.218, 1.107, 0.76, 0.965, 0.778, 0.95],
                 turn: [7.5, 0.6, -9.1, -8, -6.9, -10, 0],
                 shadows: (0.004, 0.006), lights: (0.03, 0)))
        list.append(FilmLook(.materials, "Kodachrome", exposure: 0.244, contrast: 0.759, toe: 0.45, shoulder: 0.05, black: 0.01, white: 0.97,
                 balance: (0.08, -0.06), density: 0.22, richness: [1.732, 1.598, 1.603, 0.938, 1.338, 1.389, 1.25],
                 turn: [3.3, 0.5, -9.2, 4, 7, -0.4, 0],
                 shadows: (-0.012, -0.006), lights: (0.03, 0.002)))
        list.append(FilmLook(.materials, "Ektachrome", exposure: 0.296, contrast: 0.69, toe: 0.3, shoulder: 0.05, black: 0.012, white: 0.98,
                 balance: (-0.06, 0.08), density: 0.14, richness: [1.231, 1.249, 1.231, 1.092, 1.565, 1.507, 1.15],
                 turn: [-0.1, 0.6, -1.9, 6, 6.3, -7.7, 0],
                 shadows: (-0.03, 0.002), lights: (-0.006, 0.002)))
        list.append(FilmLook(.materials, "Vision 500T", exposure: 0.248, contrast: 0.598, toe: 0.15, shoulder: 0.25, black: 0.024, white: 0.95,
                 balance: (-0.14, 0.16), density: 0.1, richness: [1.246, 1.296, 1.246, 0.9, 1.286, 1.116, 1],
                 turn: [5.5, 1.6, -5.5, 6, -4.2, -10.7, 0],
                 shadows: (-0.034, 0.008), lights: (0.012, 0.004)))
        list.append(FilmLook(.materials, "Cinestill 800T", exposure: 0.364, contrast: 0.621, toe: 0.2, shoulder: 0.1, black: 0.026, white: 0.96,
                 balance: (-0.1, 0.2), density: 0.1, richness: [1.54, 1.45, 1.375, 0.99, 1.313, 1.156, 1.1],
                 turn: [6.4, 0.1, -7.2, 10, -5.1, -11.8, 0],
                 shadows: (-0.046, 0.014), lights: (0.036, -0.004)))
        list.append(FilmLook(.materials, "Chladná Fuji", exposure: 0.264, contrast: 0.575, toe: 0.2, shoulder: 0.2, black: 0.026, white: 0.95,
                 balance: (-0.05, 0.05), density: 0.12, richness: [1.124, 1.197, 1.198, 1.265, 1.262, 1.051, 1.15],
                 turn: [-1.3, 1.2, -0.2, 9, -8.6, -11, 0],
                 shadows: (-0.02, 0.016), lights: (0.004, 0.008)))
        list.append(FilmLook(.materials, "Velvia", exposure: 0.276, contrast: 0.805, toe: 0.55, shoulder: 0, black: 0.006, white: 0.98,
                 balance: (0.02, 0), density: 0.25, richness: [1.7, 1.445, 1.7, 1.7, 1.62, 1.62, 1.87],
                 turn: [-3, 0, 2, 3, -1.4, 1.4, 0],
                 shadows: (-0.012, 0), lights: (0.012, 0)))
        list.append(FilmLook(.materials, "Bleach bypass", exposure: 0.12, contrast: 0.92, toe: 0.35, shoulder: 0.05, black: 0.006, white: 0.975,
                 balance: (-0.03, 0.02), density: 0.2, richness: [0.72, 0.66, 0.6, 0.5, 0.6, 0.62, 0.5],
                 turn: [0, 0, -3, 0, 0, 0, 0],
                 shadows: (-0.012, 0.004), lights: (0.006, 0.003)))
        list.append(FilmLook(.materials, "Tri-X", exposure: 0.296, contrast: 0.819, toe: 0.3, shoulder: 0.1, black: 0.012, white: 0.97,
                 balance: (0, 0), density: 0, richness: [0, 0, 0, 0, 0, 0, 0],
                 turn: [0, 0, 0, 0, 0, 0, 0],
                 shadows: (0, 0), lights: (0, 0)))
        return list
    }

    private static func youtube() -> [FilmLook] {
        var list: [FilmLook] = []
        list.append(FilmLook(.youtube, "Čistý", exposure: 0.388, contrast: 0.644, toe: 0.12, shoulder: 0.15, black: 0.006, white: 0.99,
                 balance: (0, 0), density: 0.04, richness: [1.319, 1.333, 1.388, 1.25, 1.306, 1.275, 1.25],
                 turn: [2.8, 0.8, -2.8, 0, -0.5, -2.3, 0],
                 shadows: (0, 0), lights: (0, 0)))
        list.append(FilmLook(.youtube, "Vlog", exposure: 0.382, contrast: 0.598, toe: 0.1, shoulder: 0.25, black: 0.03, white: 0.97,
                 balance: (0.06, -0.07), density: 0.05, richness: [1.318, 1.394, 1.313, 0.855, 1.191, 1.013, 0.9],
                 turn: [8.4, 2.1, -9.1, 0, -3.2, -12.8, 0],
                 shadows: (-0.022, 0.008), lights: (0.028, 0)))
        list.append(FilmLook(.youtube, "Cestování", exposure: 0.42, contrast: 0.667, toe: 0.22, shoulder: 0.15, black: 0.014, white: 0.98,
                 balance: (0.06, -0.05), density: 0.1, richness: [1.47, 1.391, 1.458, 0.945, 1.531, 1.325, 1.05],
                 turn: [7.2, 1.6, -8.5, 4, -0.6, -14.7, 0],
                 shadows: (-0.03, 0.01), lights: (0.034, 0)))
        list.append(FilmLook(.youtube, "Temný", exposure: -0.038, contrast: 0.713, toe: 0.35, shoulder: 0.2, black: 0.028, white: 0.93,
                 balance: (-0.02, 0.02), density: 0.08, richness: [1.085, 1.146, 1.079, 0.562, 0.881, 0.732, 0.75],
                 turn: [8.1, 2, -9, 5, -9.1, -14.2, 0],
                 shadows: (-0.03, 0.012), lights: (0.026, 0.002)))
        list.append(FilmLook(.youtube, "Technika", exposure: 0.414, contrast: 0.69, toe: 0.2, shoulder: 0.05, black: 0.01, white: 0.99,
                 balance: (-0.05, 0.06), density: 0.05, richness: [1.188, 1.057, 1.131, 1.05, 1.242, 1.187, 1.05],
                 turn: [0, 0.6, -2, 0, 0.7, -7, 0],
                 shadows: (-0.02, 0.004), lights: (-0.006, 0)))
        list.append(FilmLook(.youtube, "Teplé ráno", exposure: 0.466, contrast: 0.529, toe: 0.05, shoulder: 0.3, black: 0.03, white: 0.98,
                 balance: (0.16, -0.16), density: 0.04, richness: [1.286, 1.347, 1.274, 0.807, 0.908, 0.838, 0.95],
                 turn: [6.4, 1.3, -7.9, -8, -6.6, -1.6, 0],
                 shadows: (0.01, 0), lights: (0.046, 0)))
        list.append(FilmLook(.youtube, "Pastel", exposure: 0.55, contrast: 0.42, toe: 0, shoulder: 0.35, black: 0.045, white: 0.98,
                 balance: (0.04, 0), density: 0.02, richness: [1.106, 1.105, 1.075, 1.05, 1.075, 1.027, 1.05],
                 turn: [-0.6, -1.7, -2.8, 0, -2.6, -2.7, 0],
                 shadows: (0.004, -0.004), lights: (0.014, -0.002)))
        list.append(FilmLook(.youtube, "Oranžová a tyrkysová", exposure: 0.346, contrast: 0.713, toe: 0.3, shoulder: 0.12, black: 0.012, white: 0.97,
                 balance: (0, 0), density: 0.1, richness: [1.387, 1.493, 1.241, 0.413, 1.451, 1.255, 0.45],
                 turn: [11.8, 2.8, -21.3, 14, 1.5, -22.7, 0],
                 shadows: (-0.058, 0.018), lights: (0.05, 0)))
        return list
    }
}
