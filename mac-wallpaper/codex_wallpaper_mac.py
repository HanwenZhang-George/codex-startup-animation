#!/usr/bin/env python3
"""
Codex 龍娘動態壁紙：Mac 版（第一階段）

做法跟 Windows 版的 WallpaperHost 一樣：
  1. 確認 /Applications/ChatGPT.app 是官方 App（bundle id com.openai.codex、Team ID 2DC432GLL2）。
  2. 用 --remote-debugging-pipe 啟動它，CDP 管道接在子程序 fd 3/4。
  3. 等主視窗載入後，注入 renderer-mac.js（Mac 版介面專用；Windows 版 renderer.js 依賴的類名在 Mac 上不存在）。
  4. 用 DOM.setFileInputFiles 把本機 MP4 交給 renderer 的隱藏 <input type=file>，再呼叫 attach() 播放。
  5. 頁面重新載入時自動重新注入；ChatGPT 結束時本程式也跟著結束。

注意：本程式必須一直開著。關掉它，管道就會關閉，ChatGPT 也會跟著結束。
只用 Python 標準函式庫。

用法：
  python3 codex_wallpaper_mac.py
  python3 codex_wallpaper_mac.py --background     # 背景執行，可以關掉終端機
  python3 codex_wallpaper_mac.py --stop           # 停止背景執行（ChatGPT 會一起關閉）
"""
import argparse
import hashlib
import json
import os
import plistlib
import select
import signal
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
DEFAULT_RENDERER = os.path.join(HERE, "renderer-mac.js")  # Windows 版 renderer.js 認不得 Mac 版版面
DEFAULT_VIDEO = os.path.join(HERE, "media", "dragon-wallpaper-ambient-2k-144fps.mp4")
VIDEO_NAME = "dragon-wallpaper-ambient-2k-144fps.mp4"  # renderer.js 只接受這個檔名
VIDEO_SHA256 = "7d72905fcc39478e0d8006f712549fa78f100036fafa09d506de209acffd9eba"  # media-manifest.json
EXPECTED_BUNDLE = "com.openai.codex"
EXPECTED_TEAM = "2DC432GLL2"
STATE_DIR = os.path.expanduser("~/Library/Application Support/CodexDragonMac")
PID_FILE = os.path.join(STATE_DIR, "host.pid")
LOG_FILE = os.path.join(STATE_DIR, "host.log")
KEY = "window.__codexDragonWallpaperV1"

STRUCTURE_PROBE = r"""JSON.stringify((() => {
  const pick = re => Array.from(new Set(Array.from(document.querySelectorAll('[class]'))
      .flatMap(e => String(e.className || '').split(/\s+/)).filter(t => re.test(t)))).slice(0, 12);
  const attrs = {};
  for (const e of document.querySelectorAll('*')) for (const a of e.attributes)
    if (a.name.startsWith('data-app-shell')) attrs[a.name + '=' + a.value] = (attrs[a.name + '=' + a.value] || 0) + 1;
  return {
    root: !!document.getElementById('root'),
    windowType: document.documentElement.getAttribute('data-codex-window-type'),
    mainDefault: document.querySelectorAll('#root main[data-app-shell-main-surface="default"]').length,
    tokens: pick(/^_(MainContentSurface|WorkspaceContent|Workspace|Layout|PageSurfaceLayout|LeftPanel)_/),
    appShellAttrs: attrs,
  };
})())"""


def log(msg):
    print(time.strftime("%H:%M:%S ") + msg, flush=True)


# ---------------------------------------------------------------- App 身分
def find_app(explicit):
    if explicit:
        return explicit
    for base in ("/Applications", os.path.expanduser("~/Applications")):
        for name in ("ChatGPT.app", "Codex.app"):
            p = os.path.join(base, name)
            if os.path.isdir(p):
                return p
    return None


def app_identity(app):
    if os.path.isfile(app) and os.access(app, os.X_OK):  # 測試用：直接給執行檔
        return app, None, None
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
        info = plistlib.load(f)
    exe = os.path.join(app, "Contents", "MacOS", info.get("CFBundleExecutable", "ChatGPT"))
    team = None
    try:
        r = subprocess.run(["codesign", "--verify", "--deep", "--strict", app], capture_output=True, text=True, timeout=60)
        if r.returncode != 0:
            raise RuntimeError("codesign 驗證失敗：" + r.stderr.strip()[:200])
        r = subprocess.run(["codesign", "-dv", "--verbose=2", app], capture_output=True, text=True, timeout=20)
        for line in r.stderr.splitlines():
            if line.startswith("TeamIdentifier="):
                team = line.split("=", 1)[1]
    except FileNotFoundError:
        pass
    return exe, info.get("CFBundleIdentifier"), team


def running_pids(exe):
    out = subprocess.run(["ps", "-axo", "pid=,args="], capture_output=True, text=True).stdout
    pids = []
    for line in out.splitlines():
        pid, _, args = line.strip().partition(" ")
        args = args.strip()
        if args == exe or args.startswith(exe + " "):
            pids.append(int(pid))
    return pids


# ---------------------------------------------------------------- CDP 管道
class Cdp:
    def __init__(self, wfd, rfd, proc):
        self.w, self.r, self.proc = wfd, rfd, proc
        self.buf = b""
        self.next_id = 0
        self.replies = {}
        self.events = []

    def _read(self, timeout):
        if self.proc.poll() is not None:
            raise EOFError("ChatGPT 已結束")
        ready, _, _ = select.select([self.r], [], [], timeout)
        if not ready:
            return
        chunk = os.read(self.r, 1 << 20)
        if not chunk:
            raise EOFError("CDP 管道已關閉")
        self.buf += chunk
        while b"\0" in self.buf:
            raw, self.buf = self.buf.split(b"\0", 1)
            m = json.loads(raw.decode("utf-8"))
            if "id" in m:
                self.replies[m["id"]] = m
            else:
                self.events.append(m)
                del self.events[:-200]

    def pump(self, seconds):
        end = time.time() + seconds
        while True:
            left = end - time.time()
            if left <= 0:
                return
            self._read(left)

    def send(self, method, params=None, session=None, timeout=10.0):
        self.next_id += 1
        mid = self.next_id
        msg = {"id": mid, "method": method, "params": params or {}}
        if session:
            msg["sessionId"] = session
        data = json.dumps(msg).encode() + b"\0"
        while data:
            n = os.write(self.w, data)
            data = data[n:]
        end = time.time() + timeout
        while mid not in self.replies:
            left = end - time.time()
            if left <= 0:
                raise TimeoutError(method + " 逾時")
            self._read(min(left, 0.5))
        m = self.replies.pop(mid)
        if "error" in m:
            raise RuntimeError(f"{method}: {m['error'].get('message')}")
        return m.get("result", {})

    def evaluate(self, session, expression, await_promise=False, timeout=10.0):
        r = self.send("Runtime.evaluate", {"expression": expression, "returnByValue": True,
                                           "awaitPromise": await_promise}, session, timeout)
        if "exceptionDetails" in r:
            d = r["exceptionDetails"]
            raise RuntimeError("頁面內錯誤：" + str(d.get("exception", {}).get("description") or d.get("text"))[:300])
        return r.get("result", {}).get("value")


TEST_MODE = os.environ.get("CODEX_DRAGON_TEST") == "1"  # 只供開發時用 Chromium 模擬


def accepted_url(url):
    if TEST_MODE and url.startswith("file://"):
        return True
    return url == "app://-/index.html" or url.startswith("app://-/index.html?")


# ---------------------------------------------------------------- 注入流程
class Window:
    def __init__(self, target_id):
        self.target_id = target_id
        self.session = None
        self.installed_at = 0
        self.attach_tries = 0
        self.last_code = None
        self.reported_layout = False
        self.audited = False


def install(cdp, win, renderer_src, video):
    s = win.session
    ready = cdp.evaluate(s, "JSON.stringify({root:!!document.getElementById('root'),body:!!document.body,"
                            "api:'__codexDragonWallpaperV1' in window, proto:location.protocol})")
    ready = json.loads(ready)
    if ready["proto"] != "app:" and not TEST_MODE:
        return
    if ready["api"]:
        return "present"
    if not (ready["root"] and ready["body"]):
        return "waiting-root"
    r = cdp.evaluate(s, renderer_src, timeout=5)
    if not r or not r.get("ok"):
        log(f"⚠️  renderer 安裝失敗：{r}")
        return "install-failed"
    doc = cdp.send("DOM.getDocument", {"depth": 0}, s)
    node = cdp.send("DOM.querySelector", {"nodeId": doc["root"]["nodeId"], "selector": "#codex-dragon-file-v1"}, s)
    if not node.get("nodeId"):
        log("⚠️  找不到 renderer 的檔案輸入框")
        return "install-failed"
    cdp.send("DOM.setFileInputFiles", {"files": [video], "nodeId": node["nodeId"]}, s)
    win.installed_at = time.time()
    win.attach_tries = 0
    win.reported_layout = False
    log("✅ 已注入 renderer 並交付壁紙影片")
    return "installed"


def try_attach(cdp, win):
    s = win.session
    st = cdp.evaluate(s, f"JSON.stringify({KEY}.status())")
    st = json.loads(st)
    if st.get("attached") and not st.get("disposed"):
        code = st.get("code")
        if code != win.last_code:
            win.last_code = code
            log(f"   壁紙狀態：{code}（播放中={st.get('playing')}，影片 {st.get('videoWidth')}x{st.get('videoHeight')}）")
        if not win.audited and time.time() - win.installed_at > 8:
            win.audited = True
            audit = cdp.evaluate(s, f"JSON.stringify(typeof {KEY}.audit === 'function' ? {KEY}.audit() : null)")
            audit = json.loads(audit) if audit else None
            if audit:
                n = len(audit.get("stillOpaque", []))
                log(f"ℹ️  背景檢查：還有 {n} 個大面積區塊不透明。如果畫面仍有地方沒透出壁紙，請把下面這段貼回來：")
                print(json.dumps(audit, ensure_ascii=False), flush=True)
        return
    win.attach_tries += 1
    r = cdp.evaluate(s, f"{KEY}.attach({{}}).then(r => JSON.stringify(r))", await_promise=True, timeout=20)
    r = json.loads(r) if r else {}
    if r.get("ok"):
        log("🐉 壁紙開始播放")
        win.last_code = None
        return
    code = r.get("code")
    if code == "unsupported-layout":
        if win.attach_tries in (1, 15) or (win.attach_tries % 60 == 0):
            log(f"…  目前畫面還不支援壁紙（layoutReason={st.get('layoutReason')}），會持續重試")
        if win.attach_tries == 15 and not win.reported_layout:
            win.reported_layout = True
            probe = cdp.evaluate(s, STRUCTURE_PROBE)
            log("ℹ️  版面結構（請把這段貼回來，方便調整 renderer）：")
            print(json.dumps({"status": {k: v for k, v in st.items() if k.startswith("layout")},
                              "structure": json.loads(probe)}, ensure_ascii=False, indent=2), flush=True)
    elif code != win.last_code:
        win.last_code = code
        log(f"⚠️  attach 回傳：{r}")


def run_host(args):
    app = find_app(args.app)
    if not app:
        sys.exit("找不到 ChatGPT.app，請用 --app 指定路徑")
    exe, bundle, team = app_identity(app)
    if app.endswith(".app") and not args.skip_identity:
        if bundle != EXPECTED_BUNDLE or team != EXPECTED_TEAM:
            sys.exit(f"身分不符：bundle={bundle} team={team}，預期 {EXPECTED_BUNDLE} / {EXPECTED_TEAM}。"
                     "為安全起見不注入。")
    log(f"App：{app}（bundle {bundle}，Team {team}）")

    renderer_src = open(args.renderer, encoding="utf-8").read()
    video = os.path.abspath(args.video)
    if os.path.basename(video) != VIDEO_NAME or not os.path.isfile(video):
        sys.exit(f"找不到壁紙影片：{video}（檔名必須是 {VIDEO_NAME}）")
    if video == os.path.abspath(DEFAULT_VIDEO):
        h = hashlib.sha256()
        with open(video, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 22), b""):
                h.update(chunk)
        if h.hexdigest() != VIDEO_SHA256:
            sys.exit("壁紙影片的 SHA-256 不符，檔案可能損壞或不完整，請重新取得。")

    if running_pids(exe):
        sys.exit("ChatGPT 正在執行。請先按 ⌘Q 完全結束它，再執行本程式。")

    c_read, p_write = os.pipe()
    p_read, c_write = os.pipe()

    def child_setup():
        os.setsid()
        a, b = os.dup(c_read), os.dup(c_write)
        os.dup2(a, 3)
        os.dup2(b, 4)

    os.makedirs(STATE_DIR, exist_ok=True)
    child_log = open(os.path.join(STATE_DIR, "chatgpt-stdout.log"), "wb")
    proc = subprocess.Popen([exe, "--remote-debugging-pipe"] + args.extra_arg,
                            stdin=subprocess.DEVNULL, stdout=child_log, stderr=child_log,
                            pass_fds=(3, 4, c_read, c_write), preexec_fn=child_setup, close_fds=True)
    os.close(c_read)
    os.close(c_write)
    log(f"已啟動 ChatGPT（pid {proc.pid}）")
    cdp = Cdp(p_write, p_read, proc)
    v = cdp.send("Browser.getVersion", timeout=30)
    log(f"CDP 已連線：{v.get('product')}")

    windows = {}
    try:
        while True:
            targets = cdp.send("Target.getTargets")["targetInfos"]
            live = set()
            for t in targets:
                if t.get("type") != "page" or not accepted_url(t.get("url", "")):
                    continue
                tid = t["targetId"]
                live.add(tid)
                win = windows.get(tid)
                if win is None:
                    win = windows[tid] = Window(tid)
                    win.session = cdp.send("Target.attachToTarget", {"targetId": tid, "flatten": True})["sessionId"]
                    log(f"找到 ChatGPT 視窗（共 {len(live)} 個）")
                try:
                    state = install(cdp, win, renderer_src, video)
                    if state in ("present", "installed"):
                        try_attach(cdp, win)
                except (RuntimeError, TimeoutError) as e:
                    log(f"⚠️  {e}")
            for tid in list(windows):
                if tid not in live:
                    windows.pop(tid)
            cdp.pump(2.0)
    except EOFError as e:
        log(f"ChatGPT 已關閉，壁紙程式結束（{e}）")
    except KeyboardInterrupt:
        log("收到中斷，結束（ChatGPT 會一起關閉）")
    finally:
        try:
            if os.path.exists(PID_FILE) and int(open(PID_FILE).read()) == os.getpid():
                os.remove(PID_FILE)
        except (OSError, ValueError):
            pass
        for fd in (p_write, p_read):
            try:
                os.close(fd)
            except OSError:
                pass


# ---------------------------------------------------------------- 背景模式
def start_background(argv):
    os.makedirs(STATE_DIR, exist_ok=True)
    if os.path.exists(PID_FILE):
        try:
            pid = int(open(PID_FILE).read())
            os.kill(pid, 0)
            sys.exit(f"已經在背景執行（pid {pid}）。要停止請用 --stop")
        except (ValueError, ProcessLookupError, PermissionError):
            pass
    cmd = [sys.executable, os.path.abspath(__file__)] + [a for a in argv if a != "--background"]
    with open(LOG_FILE, "ab") as out:
        p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=out, stderr=out, start_new_session=True)
    open(PID_FILE, "w").write(str(p.pid))
    print(f"已在背景啟動（pid {p.pid}）。記錄檔：{LOG_FILE}")
    print("可以關掉這個終端機視窗。之後請用這個程式來開 ChatGPT，不要直接點 App 圖示。")


def stop_background():
    try:
        pid = int(open(PID_FILE).read())
        os.kill(pid, signal.SIGINT)
        print(f"已停止（pid {pid}）")
    except Exception:
        print("沒有在背景執行")
    try:
        os.remove(PID_FILE)
    except OSError:
        pass


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app")
    ap.add_argument("--renderer", default=DEFAULT_RENDERER)
    ap.add_argument("--video", default=DEFAULT_VIDEO)
    ap.add_argument("--background", action="store_true")
    ap.add_argument("--stop", action="store_true")
    ap.add_argument("--skip-identity", action="store_true", help="測試用：不檢查 App 身分")
    ap.add_argument("--extra-arg", action="append", default=[], help="測試用：額外傳給 App 的參數")
    a = ap.parse_args()
    if a.stop:
        return stop_background()
    if a.background:
        return start_background(sys.argv[1:])
    run_host(a)


if __name__ == "__main__":
    main()
