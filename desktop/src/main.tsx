import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { listen } from "@tauri-apps/api/event";
import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { DomPosition, dispose, type Chart } from "klinecharts";
import {
  applyChartTheme,
  indicatorPanes,
  makeChart,
  overlays,
  transitionChart,
  type Series,
} from "./chart";
import { SettingsModal } from "./SettingsModal";
import logo from "./logo.png";
import "./style.css";

const periods = {
  m5: "5分",
  m30: "30分",
  m60: "60分",
  day: "日K",
  week: "周K",
  month: "月K",
};
function symbol(input: string) {
  const s = input.trim().toLowerCase();
  if (/^(sh|sz|bj)\d{6}$/.test(s)) return s;
  if (/^(hk)?\d{1,5}$/.test(s))
    return "hk" + s.replace("hk", "").padStart(5, "0");
  if (!/^\d{6}$/.test(s)) return "";
  if (/^[56]/.test(s)) return "sh" + s;
  if (/^[013]/.test(s)) return "sz" + s;
  return /^(4|8|920)/.test(s) ? "bj" + s : "";
}

const systemTheme = matchMedia("(prefers-color-scheme: dark)");

function App() {
  const [theme, setTheme] = useState(() =>
    ["light", "dark"].includes(localStorage.theme) ? localStorage.theme : "system",
  );
  const [systemDark, setSystemDark] = useState(systemTheme.matches);
  const dark = theme === "system" ? systemDark : theme === "dark";
  useEffect(() => {
    const sync = () => setSystemDark(systemTheme.matches);
    systemTheme.addEventListener("change", sync);
    sync();
    return () => systemTheme.removeEventListener("change", sync);
  }, []);
  useEffect(() => {
    localStorage.theme = theme;
  }, [theme]);
  const node = useRef<HTMLDivElement>(null),
    chart = useRef<Chart | null>(null);
  const [code, setCode] = useState(localStorage.code || "sh600519"),
    [input, setInput] = useState("");
  const [period, setPeriod] = useState("day"),
    [data, setData] = useState<Series & { code: string; period: string }>();
  const snapshot = useRef<HTMLCanvasElement>(null);
  const displayed = useRef("");
  const switching = data?.code !== code || data?.period !== period;
  const target =
    code.toUpperCase() + " · " + periods[period as keyof typeof periods];
  const [loading, setLoading] = useState(true);
  const [follow, setFollow] = useState(localStorage.follow === "true"),
    [reason, setReason] = useState("");
  const needsPermission = follow && reason === "AX_PERMISSION_REQUIRED";
  function permissionAction(reveal: boolean) {
    invoke("accessibility_settings", { reveal }).catch(() =>
      setStatus("请手动打开系统设置 → 隐私与安全性 → 辅助功能"),
    );
  }
  const [pin, setPin] = useState(localStorage.pin === "true"),
    [pen, setPen] = useState(true),
    [zone, setZone] = useState(true);
  const [strict, setStrict] = useState(localStorage.strict === "true");
  const [engine, setEngine] = useState<"chanpy" | "czsc">(() =>
    localStorage.engine === "czsc" ? "czsc" : "chanpy",
  );
  const [labels, setLabels] = useState(localStorage.labels !== "false");
  const panes = useRef<ReturnType<typeof indicatorPanes> | null>(null);
  const dividers = useRef<HTMLDivElement>(null);
  const [volume, setVolume] = useState(localStorage.volume !== "false");
  const [macd, setMacd] = useState(localStorage.macd !== "false");
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [stale, setStale] = useState(false);
  const analysis =
    engine === "chanpy"
      ? strict
        ? data?.chanpy_strict
        : data?.chanpy_standard
      : strict
        ? data?.strict
        : data?.standard;
  useEffect(() => {
    localStorage.strict = String(strict);
    localStorage.engine = engine;
    localStorage.labels = String(labels);
  }, [strict, engine, labels]);
  const [status, setStatus] = useState(""),
    [refresh, setRefresh] = useState(0);
  useEffect(() => {
    const pending = listen<string>("tray-action", ({ payload }) => {
      if (payload === "refresh") setRefresh((x) => x + 1);
      if (payload === "follow") setFollow((x) => !x);
      if (payload === "pin") setPin((x) => !x);
      if (payload === "settings") setSettingsOpen(true);
    });
    const onKey = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key === ",") {
        e.preventDefault();
        setSettingsOpen(true);
      }
    };
    window.addEventListener("keydown", onKey);
    return () => {
      window.removeEventListener("keydown", onKey);
      void pending.then((unlisten) => unlisten());
    };
  }, []);
  useLayoutEffect(() => {
    const el = node.current!;
    const c = (chart.current = makeChart(el));
    panes.current = indicatorPanes(c);
    const observer = new ResizeObserver(() => c.resize());
    observer.observe(el);
    return () => {
      observer.disconnect();
      panes.current = null;
      dispose(el);
    };
  }, []);
  useLayoutEffect(() => {
    document.documentElement.dataset.theme = dark ? "dark" : "light";
    snapshot.current!.getAnimations().forEach((animation) => animation.cancel());
    applyChartTheme(chart.current!, dark);
  }, [dark]);
  useLayoutEffect(() => {
    const c = chart.current!;
    const controls = dividers.current!;
    if (displayed.current) transitionChart(node.current!, snapshot.current!);
    panes.current?.(volume, macd);
    // A collapsed pane shares the next visible divider, or the time axis.
    const align = () => {
      const axis = c.getSize("x_axis_pane")?.top ?? 0;
      const lower = c.getSize("MACD")?.top ?? axis;
      const upper = c.getSize("VOL")?.top ?? lower;
      const yAxisW = c.getSize("candle_pane", DomPosition.YAxis)?.width ?? 64;
      controls.style.setProperty("--vol-top", upper + "px");
      controls.style.setProperty("--macd-top", lower + "px");
      controls.style.setProperty("--pane-right", Math.round(yAxisW) + 10 + "px");
      controls.classList.toggle("joined", lower - upper < 40);
    };
    const observer = new ResizeObserver(align);
    for (const id of ["candle_pane", "VOL", "MACD", "x_axis_pane"]) {
      const pane = c.getDom(id);
      if (pane) observer.observe(pane);
    }
    align();
    localStorage.volume = String(volume);
    localStorage.macd = String(macd);
    return () => observer.disconnect();
  }, [volume, macd]);
  useEffect(() => {
    getCurrentWindow()
      .setAlwaysOnTop(pin)
      .then(() => (localStorage.pin = String(pin)))
      .catch(() => {
        setPin(false);
        setStatus("无法设置置顶");
      });
  }, [pin]);
  useEffect(() => {
    localStorage.follow = String(follow);
    if (!follow) {
      setReason("");
      return;
    }
    setReason("正在连接同花顺…");
    let active = true,
      timer: number;
    async function poll() {
      try {
        const selected = await invoke<string>("follow");
        if (active) {
          setReason("已连接同花顺");
          setCode(selected);
        }
      } catch (e) {
        if (active) setReason(String(e));
      }
      if (active) timer = window.setTimeout(poll, 1200);
    }
    poll();
    return () => {
      active = false;
      clearTimeout(timer);
    };
  }, [follow]);
  useLayoutEffect(() => {
    localStorage.code = code;
    const key = code + ":" + period;
    let active = true,
      timer: number;
    async function load() {
      const replace = displayed.current !== key;
      setLoading(replace);
      if (replace) setStale(false);
      setStatus("更新中…");
      try {
        const next = await invoke<Series>("series", { code, period });
        if (!active) return;
        const c = chart.current!,
          old = c.getDataList();
        if (
          !replace &&
          old.length === next.bars.length &&
          old
            .slice(0, -1)
            .every((b, i) => JSON.stringify(b) === JSON.stringify(next.bars[i]))
        ) {
          c.updateData(next.bars.at(-1)!);
        } else {
          if (replace && displayed.current)
            transitionChart(node.current!, snapshot.current!);
          c.applyNewData(next.bars);
        }
        displayed.current = key;
        setData({ ...next, code, period });
        setLoading(false);
        setStale(false);
        setStatus("更新于 " + new Date().toLocaleTimeString("zh-CN"));
      } catch (e) {
        if (active) {
          setLoading(false);
          setStale(true);
          setStatus(String(e));
        }
      }
      if (active)
        timer = window.setTimeout(load, /^m\d/.test(period) ? 15000 : 60000);
    }
    load();
    return () => {
      active = false;
      clearTimeout(timer);
    };
  }, [code, period, refresh]);
  useLayoutEffect(() => {
    if (!analysis) return;
    const c = chart.current!;
    overlays(c, analysis, pen, zone, labels, dark);
  }, [analysis, pen, zone, labels, dark]);
  const last = data?.bars.at(-1),
    prev = data?.bars.at(-2);
  const pct =
    last && prev && prev.close > 0
      ? (last.close / prev.close - 1) * 100
      : undefined;
  return (
    <main>
      <header>
        <img src={logo} width="30" />
        <form
          onSubmit={(e) => {
            e.preventDefault();
            const next = symbol(input);
            if (!next) {
              setStatus("请输入 6 位股票代码或 HK01357");
              return;
            }
            setFollow(false);
            setInput("");
            setCode(next);
            setRefresh((x) => x + 1);
          }}
        >
          <input
            aria-label="股票代码"
            value={input}
            placeholder="输入代码，回车切换"
            onChange={(e) => setInput(e.target.value)}
          />
        </form>
        <span className="space" />
        <select
          aria-label="算法风格"
          title="保守型（chan.py） / 积极型（CZSC）"
          value={engine}
          onChange={(e) => setEngine(e.target.value as "chanpy" | "czsc")}
        >
          <option value="chanpy">保守型</option>
          <option value="czsc">积极型</option>
        </select>
        <button onClick={() => setRefresh((x) => x + 1)}>刷新</button>
      </header>
      <section>
        <b>{data?.name}</b>
        <small>
          {(data?.code ?? code).toUpperCase()}
          {switching &&
            data &&
            " · " + periods[data.period as keyof typeof periods]}
        </small>
        <strong
          style={{
            color:
              pct === undefined || pct === 0
                ? "inherit"
                : pct > 0
                  ? "var(--up)"
                  : "var(--down)",
          }}
        >
          {last?.close.toFixed(3)}{" "}
          {pct !== undefined && (
            <small>
              {pct > 0 ? "+" : ""}
              {pct.toFixed(2)}%
            </small>
          )}
        </strong>
        <span className="space" />
        <small>
          {last &&
            new Date(last.timestamp).toLocaleString("zh-CN", {
              timeZone: "Asia/Shanghai",
              dateStyle: "medium",
              timeStyle: /^m\d/.test(data?.period ?? period)
                ? "short"
                : undefined,
            })}{" "}
          {data?.adjusted ? "前复权" : ""}
        </small>
      </section>
      <nav>
        {Object.entries(periods).map(([id, label]) => (
          <button
            key={id}
            aria-pressed={period === id}
            onClick={() => setPeriod(id)}
          >
            {label}
          </button>
        ))}
        <span className="space" />
        <button aria-pressed={pen} onClick={() => setPen(!pen)}>
          笔
        </button>
        <button aria-pressed={zone} onClick={() => setZone(!zone)}>
          中枢
        </button>
        <button aria-pressed={labels} onClick={() => setLabels(!labels)}>
          买卖点
        </button>
        <button
          title={
            engine === "chanpy"
              ? "chan.py 严格笔（bi_strict=True）"
              : "基于 CZSC 笔，要求至少 7 根原始 K 线且分型价格区间分离"
          }
          aria-pressed={strict}
          onClick={() => setStrict(!strict)}
        >
          严格笔
        </button>
        <button onClick={() => chart.current?.scrollToRealTime()}>
          回到最新
        </button>
      </nav>
      {needsPermission && (
        <div className="permission" role="alert">
          <div>
            <strong>跟随已暂停 · 需要辅助功能权限</strong>
            <div>
              请允许当前版本的
              MantaStock。若已开启仍无效，请移除旧条目，再把当前应用拖入列表并开启。
            </div>
          </div>
          <button onClick={() => permissionAction(true)}>定位当前应用</button>
          <button onClick={() => permissionAction(false)}>打开辅助功能</button>
        </div>
      )}
      <aside
        role="status"
        className={
          stale || switching ? "neutral" : (analysis?.alert?.tone ?? "neutral")
        }
      >
        {switching && loading ? (
          "正在切换至 " + target + "…"
        ) : switching && stale ? (
          target + " 加载失败，点击刷新重试"
        ) : stale ? (
          data ? (
            "行情更新失败，保留上次图表，暂停预警"
          ) : (
            "暂无行情，请重试"
          )
        ) : analysis?.alert ? (
          <>
            <b>{analysis.alert.tag}</b>
            {analysis.alert.message}
            {analysis.alert.tone !== "neutral" && " · 未确认"}
          </>
        ) : data ? (
          "暂无有效中枢"
        ) : (
          "正在获取行情…"
        )}
      </aside>
      <div className="chart" aria-busy={loading}>
        <div ref={node} className="chart-host" />
        <canvas ref={snapshot} className="chart-snapshot" aria-hidden="true" />
        {switching && (loading || stale) && (
          <div className="chart-mask">
            {loading ? (
              <span className="loading-pill">正在加载 {target}</span>
            ) : (
              <button onClick={() => setRefresh((x) => x + 1)}>
                {data ? "当前为上次行情 · " : ""}重试加载 {target}
              </button>
            )}
          </div>
        )}
        <div
          ref={dividers}
          className="pane-controls"
          role="group"
          aria-label="副图"
        >
          <button
            className="volume-toggle"
            aria-expanded={volume}
            onPointerDown={(e) => e.stopPropagation()}
            onMouseDown={(e) => e.stopPropagation()}
            onClick={() => setVolume(!volume)}
            title={volume ? "收起成交量" : "展开成交量"}
          >
            成交量
          </button>
          <button
            className="macd-toggle"
            aria-expanded={macd}
            onPointerDown={(e) => e.stopPropagation()}
            onMouseDown={(e) => e.stopPropagation()}
            onClick={() => setMacd(!macd)}
            title={macd ? "收起 MACD" : "展开 MACD"}
          >
            MACD
          </button>
        </div>
      </div>
      <footer>
        <span>
          {needsPermission ? "等待授权" : follow ? reason : "手动选股"} ·{" "}
          {data?.bars.length ?? 0} 根 ·{" "}
          {engine === "chanpy" ? "保守型 (chan.py)" : "积极型 (CZSC)"}{" "}
          {analysis?.signals.length ?? 0} 个信号
          {labels && analysis?.provisional ? " · ? 未确认" : ""}
        </span>
        <span>{status}</span>
      </footer>
      <SettingsModal
        open={settingsOpen}
        onClose={() => setSettingsOpen(false)}
        follow={follow}
        setFollow={setFollow}
        pin={pin}
        setPin={setPin}
        theme={theme}
        setTheme={setTheme}
        volume={volume}
        setVolume={setVolume}
        macd={macd}
        setMacd={setMacd}
        pen={pen}
        setPen={setPen}
        zone={zone}
        setZone={setZone}
        labels={labels}
        setLabels={setLabels}
        strict={strict}
        setStrict={setStrict}
        engine={engine}
        setEngine={setEngine}
        followReason={reason}
        onLocateApp={() => permissionAction(true)}
        onOpenAccessibility={() => permissionAction(false)}
      />
    </main>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
