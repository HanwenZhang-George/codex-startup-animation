#!/usr/bin/env python3
"""
Codex for Mac 可行性測試：能不能用 --remote-debugging-pipe 接上 Codex？
（2026-07 起 Codex 桌面版已併入 /Applications/ChatGPT.app，bundle id 仍是 com.openai.codex）

做的事（全部唯讀、無害）：
  1. 找到 Codex.app，讀出 bundle id / 版本 / 簽章 Team ID。
  2. 用 --remote-debugging-pipe 啟動 Codex，CDP 管道接在子程序的 fd 3（我們寫）/ fd 4（我們讀）。
  3. 送 Browser.getVersion、Target.getTargets。
  4. 附加到主視窗，用 Runtime.evaluate 讀 document.title、視窗大小（不改任何東西）。
  5. 把結果印出來並存成 JSON 報告。

不會改 Codex 的任何檔案、設定或頁面內容。
只用 Python 標準函式庫。

用法：
  python3 codex_cdp_probe.py                 # 自動找 /Applications/ChatGPT.app 或 Codex.app
  python3 codex_cdp_probe.py --app "/路徑/Codex.app"
  python3 codex_cdp_probe.py --no-wait       # 測完不等待，直接關閉管道
"""
import argparse
import json
import os
import plistlib
import select
import signal
import subprocess
import sys
import time

REPORT = {"steps": [], "ok": False}


def step(name, ok, detail=None):
    mark = "✅" if ok else "❌"
    print(f"{mark} {name}" + (f"：{detail}" if detail is not None else ""))
    REPORT["steps"].append({"step": name, "ok": ok, "detail": detail})


def find_app(explicit):
    if explicit:
        return explicit
    # 2026-07 起 Codex 桌面版併入 ChatGPT 桌面版：/Applications/ChatGPT.app（bundle id com.openai.codex）
    candidates = []
    for base in ("/Applications", os.path.expanduser("~/Applications")):
        for name in ("ChatGPT.app", "Codex.app"):
            candidates.append(os.path.join(base, name))
    fallback = None
    for p in candidates:
        if not os.path.isdir(p):
            continue
        try:
            with open(os.path.join(p, "Contents", "Info.plist"), "rb") as f:
                bid = plistlib.load(f).get("CFBundleIdentifier", "")
        except Exception:
            bid = ""
        if bid == "com.openai.codex":
            return p
        fallback = fallback or p
    if fallback:
        return fallback
    try:
        out = subprocess.run(
            ["mdfind", "kMDItemContentType == 'com.apple.application-bundle' && kMDItemFSName == 'Codex*.app'"],
            capture_output=True, text=True, timeout=10).stdout.split("\n")
        for line in out:
            if line.endswith(".app"):
                return line
    except Exception:
        pass
    return None


def resolve_executable(app):
    """回傳 (執行檔路徑, Info.plist 資料)。app 也可以直接是執行檔（測試用）。"""
    if os.path.isfile(app) and os.access(app, os.X_OK):
        return app, {}
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as f:
        info = plistlib.load(f)
    exe = os.path.join(app, "Contents", "MacOS", info.get("CFBundleExecutable", "Codex"))
    return exe, info


def team_id(app):
    try:
        r = subprocess.run(["codesign", "-dv", "--verbose=2", app], capture_output=True, text=True, timeout=20)
        for line in r.stderr.splitlines():
            if line.startswith("TeamIdentifier="):
                return line.split("=", 1)[1]
    except Exception:
        pass
    return None


def running_pids(exe):
    """找出命令列以這個執行檔開頭的程序（不含 Helper 與本腳本）。"""
    try:
        out = subprocess.run(["ps", "-axo", "pid=,args="], capture_output=True, text=True).stdout
    except Exception:
        return []
    pids = []
    for line in out.splitlines():
        pid, _, args = line.strip().partition(" ")
        args = args.strip()
        if args == exe or args.startswith(exe + " "):
            pids.append(int(pid))
    return pids


class Pipe:
    def __init__(self, wfd, rfd, proc):
        self.w, self.r, self.proc = wfd, rfd, proc
        self.buf = b""
        self.next_id = 0
        self.events = []

    def send(self, method, params=None, session=None, timeout=10.0):
        self.next_id += 1
        mid = self.next_id
        msg = {"id": mid, "method": method, "params": params or {}}
        if session:
            msg["sessionId"] = session
        os.write(self.w, json.dumps(msg).encode() + b"\0")
        deadline = time.time() + timeout
        while True:
            while b"\0" in self.buf:
                raw, self.buf = self.buf.split(b"\0", 1)
                m = json.loads(raw.decode("utf-8"))
                if m.get("id") == mid:
                    if "error" in m:
                        raise RuntimeError(f"{method} 回傳錯誤：{m['error']}")
                    return m.get("result", {})
                self.events.append(m.get("method"))
            left = deadline - time.time()
            if left <= 0:
                raise TimeoutError(f"{method} 在 {timeout:.0f} 秒內沒有回應")
            if self.proc.poll() is not None:
                raise RuntimeError(f"Codex 已結束（exit code {self.proc.returncode}）")
            ready, _, _ = select.select([self.r], [], [], min(left, 0.5))
            if ready:
                chunk = os.read(self.r, 65536)
                if not chunk:
                    raise RuntimeError("管道被 Codex 關閉（EOF）——可能不支援 --remote-debugging-pipe")
                self.buf += chunk


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", help="Codex.app 路徑（預設自動尋找）")
    ap.add_argument("--no-wait", action="store_true", help="測完立刻關閉管道（Codex 很可能會跟著結束）")
    ap.add_argument("--extra-arg", action="append", default=[], help="額外傳給 Codex 的參數（測試用）")
    ap.add_argument("--report", default=os.path.expanduser("~/Desktop/codex-cdp-probe-report.json"))
    a = ap.parse_args()

    REPORT["platform"] = sys.platform
    app = find_app(a.app)
    if not app:
        step("找到 Codex.app", False, "在 /Applications 與 ~/Applications 都找不到 ChatGPT.app 或 Codex.app，請用 --app 指定路徑")
        return finish(a)
    try:
        exe, info = resolve_executable(app)
    except Exception as e:
        step("讀取 Info.plist", False, str(e))
        return finish(a)
    step("找到 Codex.app", True, app)
    REPORT["app"] = {
        "path": app,
        "bundle_id": info.get("CFBundleIdentifier"),
        "version": info.get("CFBundleShortVersionString"),
        "build": info.get("CFBundleVersion"),
        "team_id": team_id(app) if app.endswith(".app") else None,
        "electron": os.path.isdir(os.path.join(app, "Contents", "Frameworks", "Electron Framework.framework")),
    }
    print(f"   bundle id = {REPORT['app']['bundle_id']}，版本 = {REPORT['app']['version']}，Team ID = {REPORT['app']['team_id']}，Electron = {REPORT['app']['electron']}")
    if app.endswith(".app") and not REPORT["app"]["electron"]:
        print("   ⚠️  這個 App 看起來不是 Electron，--remote-debugging-pipe 很可能無效（仍會試一次）")

    pids = running_pids(exe)
    if pids:
        step("Codex 未在執行", False,
             "Codex 正在執行中。請先完全結束 ChatGPT/Codex（⌘Q），再重跑本腳本；"
             "否則新的程序會把參數交給舊視窗後直接結束，測不到管道。")
        return finish(a)

    # 建兩條管道：to_child（子程序 fd 3 讀）、from_child（子程序 fd 4 寫）
    c_read, p_write = os.pipe()
    p_read, c_write = os.pipe()

    def child_setup():
        os.setsid()  # 不跟這個終端機的 Ctrl+C 一起被殺
        # 先複製到高位 fd，避免 c_read/c_write 本身就是 3 或 4 時互相覆蓋
        a, b = os.dup(c_read), os.dup(c_write)
        os.dup2(a, 3)
        os.dup2(b, 4)

    log_path = os.path.join(os.path.dirname(os.path.abspath(a.report)), "codex-cdp-probe-codex.log")
    log = open(log_path, "wb")
    args = [exe, "--remote-debugging-pipe"] + a.extra_arg
    try:
        # 3/4 要列入 pass_fds，否則 close_fds 會在 preexec 之後把它們關掉
        proc = subprocess.Popen(args, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                pass_fds=(3, 4, c_read, c_write), preexec_fn=child_setup, close_fds=True)
    except Exception as e:
        step("以 --remote-debugging-pipe 啟動 Codex", False, str(e))
        return finish(a)
    os.close(c_read)
    os.close(c_write)
    step("以 --remote-debugging-pipe 啟動 Codex", True, f"pid {proc.pid}")

    pipe = Pipe(p_write, p_read, proc)
    try:
        v = pipe.send("Browser.getVersion", timeout=20)
        step("CDP Browser.getVersion", True, f"{v.get('product')}，protocol {v.get('protocolVersion')}")
        REPORT["browser"] = v

        page = None
        for _ in range(30):  # 等主視窗出現，最多約 15 秒
            t = pipe.send("Target.getTargets")["targetInfos"]
            pages = [x for x in t if x.get("type") == "page"]
            if pages:
                page = pages[0]
                break
            time.sleep(0.5)
        REPORT["targets"] = [{"type": x.get("type"), "scheme": (x.get("url") or "").split(":", 1)[0]} for x in t]
        step("CDP Target.getTargets", page is not None,
             f"{len(t)} 個 target，其中 {len([x for x in t if x.get('type') == 'page'])} 個 page")
        if page:
            s = pipe.send("Target.attachToTarget", {"targetId": page["targetId"], "flatten": True})["sessionId"]
            step("附加到主視窗", True)
            expr = ("JSON.stringify({title:document.title, scheme:location.protocol, "
                    "w:innerWidth, h:innerHeight, ready:document.readyState, "
                    "bodyBg:document.body?getComputedStyle(document.body).backgroundColor:null})")
            r = pipe.send("Runtime.evaluate", {"expression": expr, "returnByValue": True}, session=s)
            val = json.loads(r["result"]["value"])
            REPORT["page"] = val
            step("Runtime.evaluate（唯讀）", True, val)
            REPORT["ok"] = True
    except Exception as e:
        step("CDP 通訊", False, str(e))

    if not a.no_wait and proc.poll() is None:
        try:
            input("\n管道仍開著，Codex 可以正常使用。\n"
                  "看一下 Codex 視窗是否正常，然後按 Enter 關閉管道（Codex 可能會跟著關閉，屬預期）……")
        except (EOFError, KeyboardInterrupt):
            pass
    os.close(p_write)
    os.close(p_read)
    time.sleep(3)
    alive = proc.poll() is None
    REPORT["codex_alive_after_pipe_closed"] = alive
    print(f"ℹ️  關閉管道 3 秒後 Codex {'仍在執行' if alive else '已結束（exit ' + str(proc.returncode) + '）'}")
    print(f"   Codex 自己的輸出記錄在：{log_path}")
    return finish(a)


def finish(a):
    try:
        with open(a.report, "w", encoding="utf-8") as f:
            json.dump(REPORT, f, ensure_ascii=False, indent=2)
        print(f"\n報告已存到：{a.report}")
    except Exception as e:
        print(f"\n（報告存檔失敗：{e}）")
    print("\n結論：" + ("✅ 可以接上，Mac 版壁紙路線可行。" if REPORT["ok"] else "❌ 沒接上，請把上面輸出與報告貼回來。"))
    return 0 if REPORT["ok"] else 1


if __name__ == "__main__":
    signal.signal(signal.SIGINT, signal.default_int_handler)
    sys.exit(main())
