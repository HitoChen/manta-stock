import { useEffect, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import { listen } from "@tauri-apps/api/event";
import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { dispose, type Chart } from "klinecharts";
import { makeChart, overlays, type Series } from "./chart";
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

function App() {
  const node = useRef<HTMLDivElement>(null),
    chart = useRef<Chart | null>(null);
  const [code, setCode] = useState(localStorage.code || "sh600519"),
    [input, setInput] = useState("");
  const [period, setPeriod] = useState("day"),
    [data, setData] = useState<Series>();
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
  const [labels, setLabels] = useState(localStorage.labels !== "false");
  const [stale, setStale] = useState(false);
  const analysis = strict ? data?.strict : data?.standard;
  useEffect(() => {
    localStorage.strict = String(strict);
    localStorage.labels = String(labels);
  }, [strict, labels]);
  const [status, setStatus] = useState(""),
    [refresh, setRefresh] = useState(0);
  useEffect(() => {
    const pending = listen<string>("tray-action", ({ payload }) => {
      if (payload === "refresh") setRefresh((x) => x + 1);
      if (payload === "follow") setFollow((x) => !x);
      if (payload === "pin") setPin((x) => !x);
    });
    return () => {
      void pending.then((unlisten) => unlisten());
    };
  }, []);
  useEffect(() => {
    const el = node.current!;
    const c = (chart.current = makeChart(el));
    const observer = new ResizeObserver(() => c.resize());
    observer.observe(el);
    return () => {
      observer.disconnect();
      dispose(el);
    };
  }, []);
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
  useEffect(() => {
    localStorage.code = code;
    setData(undefined);
    setStale(false);
    chart.current!.removeOverlay();
    chart.current!.clearData();
  }, [code, period]);
  useEffect(() => {
    let active = true,
      timer: number;
    async function load() {
      setStatus("更新中…");
      try {
        const next = await invoke<Series>("series", { code, period });
        if (!active) return;
        const c = chart.current!,
          old = c.getDataList();
        if (
          old.length === next.bars.length &&
          old
            .slice(0, -1)
            .every((b, i) => JSON.stringify(b) === JSON.stringify(next.bars[i]))
        ) {
          c.updateData(next.bars.at(-1)!);
        } else c.applyNewData(next.bars);
        setData(next);
        setStale(false);
        setStatus("更新于 " + new Date().toLocaleTimeString("zh-CN"));
      } catch (e) {
        if (active) {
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
  useEffect(() => {
    if (!analysis) return;
    const c = chart.current!;
    overlays(c, analysis, pen, zone, labels);
  }, [analysis, pen, zone, labels]);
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
        <strong>MantaStock</strong>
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
        <button aria-pressed={follow} onClick={() => setFollow(!follow)}>
          跟随同花顺
        </button>
        <button aria-pressed={pin} onClick={() => setPin(!pin)}>
          置顶
        </button>
        <button onClick={() => setRefresh((x) => x + 1)}>刷新</button>
      </header>
      <section>
        <b>{data?.name}</b>
        <small>{code.toUpperCase()}</small>
        <strong
          style={{
            color:
              pct === undefined || pct === 0
                ? "inherit"
                : pct > 0
                  ? "#d53646"
                  : "#008970",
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
              timeStyle: /^m\d/.test(period) ? "short" : undefined,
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
          title="基于 CZSC 笔，要求至少 7 根原始 K 线且分型价格区间分离"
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
        className={stale ? "neutral" : (analysis?.alert?.tone ?? "neutral")}
      >
        {stale ? (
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
      <div ref={node} className="chart" />
      <footer>
        <span>
          {needsPermission ? "等待授权" : follow ? reason : "手动选股"} ·{" "}
          {data?.bars.length ?? 0} 根 · CZSC {analysis?.signals.length ?? 0}{" "}
          个信号
          {labels && analysis?.provisional ? " · ? 未确认" : ""}
        </span>
        <span>{status}</span>
      </footer>
    </main>
  );
}
createRoot(document.getElementById("root")!).render(<App />);
