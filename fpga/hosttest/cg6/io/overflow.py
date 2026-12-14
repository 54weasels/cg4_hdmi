# overflow.py: vertex arithmetic overflow probes -> overflow.txt, ovprobes.labels
import os
SP = os.path.dirname(os.path.abspath(__file__))
PRO = 'i w 100 ff w 104 0 w 10c ff w 110 ffffffff w c0 0 w c4 0 w d0 0 w d4 0 w e0 0 w e4 0 w f0 47f w f4 383'
P = []
def probe(label, body):
    P.append((label, f'w 10 0 f 512 256 96 80 0 w 108 a980ff00 w 4 14aac0 {body} r 10 d 512 256 96 80 0'))
A = 'w 804 133 w 800 234 g i'                               # point (564, 307), plain
probe('pt; rel x +7fffffff (x overflows +)', A + ' w 814 0 w 810 7fffffff g i')
probe('pt; rel y +7fffffff (y overflows +)', A + ' w 814 7fffffff w 810 0 g i')
probe('pt; rel x +7ffffd00 (no overflow)', A + ' w 814 0 w 810 7ffffd00 g i')
probe('pt x 80000100; rel x 80000140: wraps to 576 (overflow -)', 'w 804 12c w 800 80000100 g i w 814 0 w 810 80000140 g i')
probe('pt x 80000100; rel x 80000100 no: -> ff..? check', 'w 804 12c w 800 80000100 g i w 814 0 w 810 7fffff40 g i')
probe('RASTEROFFX 7fffff00, abs pt x 200 (overflow)', 'w c0 7fffff00 w 804 12c w 800 200 g i w c0 0')
probe('RASTEROFFY 7fffff00, abs pt y 200 (overflow)', 'w c4 7fffff00 w 804 200 w 800 230 g i w c4 0')
probe('overflow draw, then a plain point: sticky?', A + ' w 814 0 w 810 7fffffff g i ' + A)
probe('overflow write, no draw, then a plain point', A + ' w 814 0 w 810 7fffffff w 804 133 w 800 234 g i')
probe('line: rel x overflow at the 2nd point', 'w 844 12c w 840 230 w 854 a w 850 7fffffff g i')
probe('tri: rel y overflow', 'w 884 12c w 880 230 w 894 7fffffff w 890 10 w 894 5 w 890 5 g i')
probe('blit regs: x0 7fffffff + rel? (abs only) RASTEROFF overflow', 'w c0 7fffff00 w 80 200 w 84 12c w 90 210 w 94 130 w a0 220 w a4 12c w b0 230 w b4 130 w c0 0 l i')
open(SP + '/overflow.txt', 'w').write(PRO + '\n' + '\n'.join(b for _, b in P) + '\n')
open(SP + '/overflow.labels', 'w').write('\n'.join(l for l, _ in P) + '\n')
print(len(P), 'probes', max(len(b) for _, b in P), 'chars max')
