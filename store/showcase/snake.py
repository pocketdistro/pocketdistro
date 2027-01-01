"""Snake, in one file: python3 snake.py"""
from http.server import (
    HTTPServer, SimpleHTTPRequestHandler)

SIZE = 15   # squares on each side
SPEED = 7   # steps in a second
SNAKE = "#34d399"
APPLE = "#fb7185"

GAME = """
const c = document.querySelector("canvas"), g = c.getContext("2d")
const turn = {ArrowUp: [0,-1], ArrowDown: [0,1],
              ArrowLeft: [-1,0], ArrowRight: [1,0]}
let snake = [[9,5],[8,5],[7,5],[6,5],[6,6],[6,7],[6,8],[5,8],
             [4,8],[3,8],[3,9],[3,10]], way = [1,0], apple = [11,9], score = 9

function step() {
  const head = [(snake[0][0] + way[0] + SIZE) % SIZE,
                (snake[0][1] + way[1] + SIZE) % SIZE]
  if (snake.some(s => "" + s == "" + head)) return restart()
  snake.unshift(head)
  if ("" + head == "" + apple) { score++; place() } else snake.pop()
  draw()
}
function place() {
  do apple = [0, 0].map(() => Math.floor(Math.random() * SIZE))
  while (snake.some(s => "" + s == "" + apple))
}
function restart() {
  snake = [[4,7],[3,7],[2,7]]; way = [1,0]; score = 0; place(); draw()
}
function dot(x, y, color, r) {
  g.fillStyle = color; g.beginPath()
  g.roundRect(x * 40 + 2, y * 40 + 2, 36, 36, r); g.fill()
}
function draw() {
  g.clearRect(0, 0, 600, 600)
  for (let i = 0; i < SIZE * SIZE; i += 2) {
    g.fillStyle = "#ffffff0a"
    g.fillRect(i % SIZE * 40, Math.floor(i / SIZE) * 40, 40, 40)
  }
  dot(...apple, APPLE, 18)
  snake.forEach((s, i) => dot(...s, SNAKE, i ? 9 : 14))
  g.fillStyle = "#052e2b"
  const [x, y] = snake[0].map(v => v * 40 + 20)
  for (const k of [-8, 8]) {
    g.beginPath(); g.arc(x + way[0]*6 + way[1]*k, y + way[1]*6 + way[0]*k, 4, 0, 7); g.fill()
  }
  document.querySelector("b").textContent = score
}
const go = k => { const t = turn[k]
  if (t && t[0] != -way[0]) way = t; begin() }
let timer; const begin = () => timer ??= setInterval(step, 1000 / SPEED)
onkeydown = e => go(e.key)
document.querySelectorAll("button").forEach(b => b.onclick = () => go(b.id))
draw()
"""

PAGE = f"""<!doctype html><title>Snake</title>
<meta name="viewport" content="width=device-width">
<style>
  body {{ margin: 0; height: 100vh; display: flex; flex-direction: column; align-items: center;
         justify-content: center; gap: 2.5vh; background: #0b1f2a; color: #e6fffa;
         font: 600 20px ui-rounded, system-ui; }}
  header {{ width: min(86vw, 62vh); display: flex; justify-content: space-between; font-size: 26px; }}
  canvas {{ width: min(86vw, 62vh); background: #102a37; border-radius: 18px; }}
  nav {{ display: grid; grid-template: "a u b" "l d r" / 1fr 1fr 1fr; gap: 8px; }}
  button {{ width: 62px; height: 46px; border: 0; border-radius: 13px; background: #173d4d; color: #7ee8c6; font-size: 17px; }}
  @media (max-height: 420px) {{ nav {{ display: none; }} header, canvas {{ width: min(86vw, 72vh); }} }}
</style>
<header><span>Snake</span><b></b></header>
<canvas width="600" height="600"></canvas>
<nav><button id="ArrowUp" style="grid-area:u">▲</button><button id="ArrowLeft" style="grid-area:l">◀</button>
<button id="ArrowDown" style="grid-area:d">▼</button><button id="ArrowRight" style="grid-area:r">▶</button></nav>
<script>const SIZE = {SIZE}, SPEED = {SPEED}, SNAKE = "{SNAKE}", APPLE = "{APPLE}"
{GAME}</script>"""


class Game(SimpleHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers()
        self.wfile.write(PAGE.encode())


if __name__ == "__main__":
    print("Play at http://localhost:8137")
    HTTPServer(("127.0.0.1", 8137), Game).serve_forever()
