# Login Hero (TAO Pixel Pocket-Pull + Typewriter Loop)

Self-contained flat pixel-art interactive background animation for the iOS welcome screen (`IOSWelcomeAuthView.swift` via `LoginHeroView.swift`). Zero audio, zero network requests.

- **6-Beat Seamless Typewriter & Backspace Loop (21.6 s, 3.6 s / beat, `frame(0)` == `frame(21.6)`)**:
  - Character-by-character typewriter entry → crisp hold with blinking terracotta pixel block cursor `▊` → character-by-character backspace deletion seamlessly handing off into the next sentence.
  - **Beat 01 (Signature TAO「掏」scene)**: stitched pixel pocket (`裤兜`) → phone peeks with ping → pulls upward out of the pocket with speed lines & sparks → lights up & beams to host computer (`掏出手机就能干活` / `算力在主机 自由在手里`).
  - **Beat 02**: AI code terminal + tactile `[ ✓ ]` keycap (`让 AI 写代码` / `你去享受生活`).
  - **Beat 03**: Steaming coffee cup + phone alert flipping to green checkmark (`10 秒点个确认` / `回来项目已跑通`).
  - **Beat 04**: Gliding pixel bullet train + prompt bubble (`灵感随时发给 AI` / `下车代码已写好`).
  - **Beat 05**: Cozy pixel sofa under stars + floating remote monitor deploying `✓` (`秒连远程桌面` / `窝在沙发巡检部署`).
  - **Beat 06**: Radiant 9-ray pixel hub + all 8 AI agent keycaps (`主机跑满算力` / `手机做轻量遥控器`).
  - Adapts automatically to Chinese (`zh`) and English (`en`), Dark (`#141413`) and Light (`#FAF9F5`), Low Power Mode, and iOS Reduce Motion.
- **Touch Interaction** (forwarded from the welcome stage without blocking native login buttons):
  - **Tap or swipe left/right** on the stage: jump to the next / previous beat immediately.
  - **Tap any of the 8 agent pixel keycaps**: keycap bounce, Bayer aura, pixel sparks, and upward data packet.
  - **Drag across the stage**: illuminates the pixel dot matrix with a Bayer-dithered trail and strums across agent keycaps.

## Build

From the repo root (`9vibe/`):

```sh
node ios/App/Hero/build.mjs
```

Standalone desktop preview:

```sh
node ios/App/Hero/build.mjs --preview /tmp/hero-preview.html
```
