// Timeline & bilingual storyboard for the 21.6-second (6-beat) seamless pixel typewriter + backspace loop.
// Each 3.6 s beat types in character-by-character, holds while the pixel vignette plays, then backspaces out
// cleanly into the next sentence. Idle playback is a pure function of `t mod LOOP`, so frame(0) == frame(LOOP).

export const BEAT_COUNT = 6;
export const BEAT_SEC = 3.6;
export const LOOP = BEAT_COUNT * BEAT_SEC; // 21.6 s seamless loop
export const AGENT_COUNT = 8;

export const wrap = (x) => ((x % LOOP) + LOOP) % LOOP;

// Calm still moment for Reduce Motion: Beat 0 fully typed and phone freshly pulled out of pocket.
export const STILL = 1.65;

export const BEATS = {
  zh: [
    {
      id: "pull-pocket",
      kicker: "01 · TAO 掏 · 掏出手机，开掏！",
      line1: "掏出手机，开掏！",
      line2: "算力在主机 自由在手里",
      sub: "TAO（掏）· 远程指挥智能体写代码，不耽误吃喝玩乐",
      agents: [0, 4],
    },
    {
      id: "ai-collab",
      kicker: "02 · 专为 AI 智能体协作而生",
      line1: "让 AI 写代码",
      line2: "你去享受生活",
      sub: "看日志、审命令、发下一条 Prompt · 单手轻松搞定",
      agents: [2, 6],
    },
    {
      id: "hotpot-coffee",
      kicker: "03 · 吃火锅 / 喝咖啡时",
      line1: "10 秒点个确认",
      line2: "回来项目已跑通",
      sub: "放下手机接着吃喝玩乐 · 工作不断档",
      agents: [0, 1],
    },
    {
      id: "commute",
      kicker: "04 · 通勤 / 旅行途中",
      line1: "灵感随时发给 AI",
      line2: "下车代码已写好",
      sub: "随时随地掏出手机下达新需求 · 进度不停歇",
      agents: [3, 7],
    },
    {
      id: "couch-chill",
      kicker: "05 · 躺平 / 追剧时刻",
      line1: "秒连远程桌面",
      line2: "窝在沙发巡检部署",
      sub: "低延迟操控 Mac / Windows · 告别卡顿与误触",
      agents: [5, 2],
    },
    {
      id: "pocket-compute",
      kicker: "06 · 把算力装进口袋",
      line1: "主机跑满算力",
      line2: "手机做轻量遥控器",
      sub: "8 大智能体随时待命 · 不耗本地性能远程指挥",
      agents: [0, 1, 2, 3, 4, 5, 6, 7],
    },
  ],
  en: [
    {
      id: "pull-pocket",
      kicker: "01 · TAO · PULL OUT & SHIP",
      line1: "Pull out, let's TAO!",
      line2: "Power on host, freedom in hand",
      sub: "TAO · command your computer's AI agents from your pocket",
      agents: [0, 4],
    },
    {
      id: "ai-collab",
      kicker: "02 · BUILT FOR AI AGENTS",
      line1: "Let AI write code",
      line2: "You enjoy life",
      sub: "Review logs, approve commands & prompt one-handed",
      agents: [2, 6],
    },
    {
      id: "hotpot-coffee",
      kicker: "03 · COFFEE & HOTPOT",
      line1: "10 seconds to approve",
      line2: "Back to a green build",
      sub: "Tap continue on a ping · never break the moment",
      agents: [0, 1],
    },
    {
      id: "commute",
      kicker: "04 · COMMUTE & TRAVEL",
      line1: "Send ideas in transit",
      line2: "Code ready on arrival",
      sub: "Pull out your phone anytime to dispatch new tasks",
      agents: [3, 7],
    },
    {
      id: "couch-chill",
      kicker: "05 · COUCH & CHILL",
      line1: "Instant remote desktop",
      line2: "Debug & deploy relaxed",
      sub: "Touch-tuned low-latency Mac & Windows control",
      agents: [5, 2],
    },
    {
      id: "pocket-compute",
      kicker: "06 · POCKET COMPUTE",
      line1: "Full power on host",
      line2: "Feather-light remote",
      sub: "8 AI agents on standby · zero local battery drain",
      agents: [0, 1, 2, 3, 4, 5, 6, 7],
    },
  ],
};
