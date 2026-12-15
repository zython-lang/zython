import colorsys
from colorsys import rgb_to_hls, hls_to_rgb, rgb_to_hsv, hsv_to_rgb, rgb_to_yiq, yiq_to_rgb

def r(t):
    return tuple(round(x, 6) for x in t)

print(r(rgb_to_hls(0.2, 0.4, 0.4)), r(hls_to_rgb(0.5, 0.3, 0.3333333333)))
print(r(rgb_to_hsv(1.0, 0.5, 0.0)), r(hsv_to_rgb(0.0833333333, 1.0, 1.0)))
print(r(rgb_to_yiq(0.1, 0.2, 0.3)), r(yiq_to_rgb(0.2, 0.1, 0.05)))
print(r(rgb_to_hsv(0, 0, 0)), r(rgb_to_hls(1, 1, 1)))
print(colorsys.ONE_THIRD, colorsys.ONE_SIXTH, colorsys.TWO_THIRD)
