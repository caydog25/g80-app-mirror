"""Mirror's tile icon: 140x140, white line art on transparent (as the factory tiles): a phone and a screen."""
import sys
from PIL import Image, ImageDraw

S = 4  # draw big, shrink: smooth edges
im = Image.new('RGBA', (140 * S, 140 * S), (0, 0, 0, 0))
d = ImageDraw.Draw(im)
W = (255, 255, 255, 255)
lw = 6 * S
# the car screen (landscape), right
d.rounded_rectangle([46 * S, 30 * S, 130 * S, 86 * S], radius=6 * S, outline=W, width=lw)
d.line([70 * S, 104 * S, 106 * S, 104 * S], fill=W, width=lw)
d.line([88 * S, 86 * S, 88 * S, 104 * S], fill=W, width=lw)
# the phone (portrait), left, in front
d.rounded_rectangle([12 * S, 44 * S, 50 * S, 116 * S], radius=7 * S, outline=W, width=lw)
d.rectangle([24 * S, 103 * S, 38 * S, 107 * S], fill=W)
# the picture going across
d.polygon([(58 * S, 52 * S), (74 * S, 58 * S), (58 * S, 64 * S)], fill=W)
im = im.resize((140, 140), Image.LANCZOS)
im.save(sys.argv[1] if len(sys.argv) > 1 else 'icon.png')
