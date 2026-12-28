import pygame, random
pygame.init(); s = pygame.display.set_mode((640, 480)); pygame.display.set_caption("Snake"); c = pygame.time.Clock(); f = pygame.font.SysFont(None, 28)
b = [(16, 12), (15, 12), (14, 12)]; d = (1, 0); food = (20, 12); score = 0; run = True
while run:
    for e in pygame.event.get():
        if e.type == pygame.QUIT: run = False
        if e.type == pygame.KEYDOWN: d = {pygame.K_UP: (0, -1), pygame.K_DOWN: (0, 1), pygame.K_LEFT: (-1, 0), pygame.K_RIGHT: (1, 0)}.get(e.key, d); print("key", pygame.key.name(e.key), flush=True)
    h = ((b[0][0] + d[0]) % 32, (b[0][1] + d[1]) % 24); b.insert(0, h)
    if h == food: food = (random.randrange(32), random.randrange(24)); score += 1
    else: b.pop()
    s.fill((20, 24, 32)); [pygame.draw.rect(s, (90, 220, 120), (x * 20 + 1, y * 20 + 1, 18, 18)) for x, y in b]; pygame.draw.rect(s, (240, 90, 80), (food[0] * 20 + 2, food[1] * 20 + 2, 16, 16))
    s.blit(f.render(f"Score {score}   {c.get_fps():.0f} fps", True, (230, 230, 230)), (10, 8)); pygame.display.flip(); c.tick(10)
