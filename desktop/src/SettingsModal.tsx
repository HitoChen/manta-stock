import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";

type Props = {
  open: boolean;
  onClose: () => void;
  follow: boolean;
  setFollow: (v: boolean) => void;
  pin: boolean;
  setPin: (v: boolean) => void;
  theme: string;
  setTheme: (v: string) => void;
  volume: boolean;
  setVolume: (v: boolean) => void;
  macd: boolean;
  setMacd: (v: boolean) => void;
  pen: boolean;
  setPen: (v: boolean) => void;
  zone: boolean;
  setZone: (v: boolean) => void;
  labels: boolean;
  setLabels: (v: boolean) => void;
  strict: boolean;
  setStrict: (v: boolean) => void;
  engine: "chanpy" | "czsc";
  setEngine: (v: "chanpy" | "czsc") => void;
  followReason: string;
  onLocateApp: () => void;
  onOpenAccessibility: () => void;
};

function SwitchRow({
  title,
  desc,
  checked,
  onChange,
}: {
  title: string;
  desc: string;
  checked: boolean;
  onChange: (next: boolean) => void;
}) {
  return (
    <div className="setting-row">
      <div className="setting-meta">
        <span className="setting-title">{title}</span>
        <span className="setting-desc">{desc}</span>
      </div>
      <button
        type="button"
        role="switch"
        aria-checked={checked}
        className="switch"
        onClick={() => onChange(!checked)}
      >
        <span className="switch-thumb" />
      </button>
    </div>
  );
}

export function SettingsModal(p: Props) {
  const [axGranted, setAxGranted] = useState<boolean | null>(null);

  useEffect(() => {
    if (!p.open) return;
    let active = true;
    const check = () => {
      void invoke<boolean>("accessibility_status")
        .then((ok) => {
          if (active) setAxGranted(ok);
        })
        .catch(() => {
          if (active) setAxGranted(false);
        });
    };
    check();
    const id = window.setInterval(check, 1200);
    const onKey = (e: KeyboardEvent) => {
      if (e.key === "Escape") p.onClose();
    };
    window.addEventListener("keydown", onKey);
    return () => {
      active = false;
      window.clearInterval(id);
      window.removeEventListener("keydown", onKey);
    };
  }, [p.open, p.onClose]);

  if (!p.open) return null;

  return (
    <div
      className="settings-backdrop"
      role="dialog"
      aria-modal="true"
      aria-label="设置"
      onClick={(e) => {
        if (e.target === e.currentTarget) p.onClose();
      }}
    >
      <div className="settings-panel">
        <div className="settings-header">
          <h2>设置</h2>
          <button
            type="button"
            className="settings-close"
            aria-label="关闭设置"
            onClick={p.onClose}
          >
            ✕
          </button>
        </div>

        <div className="settings-body">
          <div className="settings-group">
            <h3>窗口与联动</h3>
            <div className="settings-card">
              <SwitchRow
                title="跟随看盘软件"
                desc={
                  p.follow
                    ? p.followReason ||
                      "支持同花顺、富途、老虎、东方财富、大智慧、雪球"
                    : "关闭后可通过顶部输入框手动切股"
                }
                checked={p.follow}
                onChange={p.setFollow}
              />
              <SwitchRow
                title="窗口始终置顶"
                desc="关闭后可被其他应用窗口覆盖"
                checked={p.pin}
                onChange={p.setPin}
              />
              <div className="setting-row">
                <div className="setting-meta">
                  <span className="setting-title">辅助功能权限</span>
                  <span className="setting-desc">
                    用于读取看盘软件当前选中的股票代码
                  </span>
                </div>
                {axGranted === true ? (
                  <span className="status-pill ok">✓ 已开启</span>
                ) : axGranted === false ? (
                  <span className="status-pill warn">未开启</span>
                ) : (
                  <span className="status-pill">检测中…</span>
                )}
              </div>
              {axGranted === false && (
                <div className="ax-guide">
                  <p>
                    1. 点击「去开启辅助功能」，在系统设置中勾选
                    MantaStock；若列表中没有，点「定位应用」后直接拖入列表。
                  </p>
                  <p>2. 开启后此处会自动变为「已开启」，即可跟随看盘软件。</p>
                  <div className="setting-actions">
                    <button type="button" onClick={p.onLocateApp}>
                      定位应用
                    </button>
                    <button
                      type="button"
                      className="primary-btn"
                      onClick={p.onOpenAccessibility}
                    >
                      去开启辅助功能
                    </button>
                  </div>
                </div>
              )}
            </div>
          </div>

          <div className="settings-group">
            <h3>外观主题</h3>
            <div className="settings-card">
              <div className="setting-row">
                <div className="setting-meta">
                  <span className="setting-title">主题模式</span>
                  <span className="setting-desc">
                    同步切换界面、K 线、中枢与买卖点配色
                  </span>
                </div>
                <div className="segmented" role="radiogroup" aria-label="外观主题">
                  {[
                    ["system", "跟随系统"],
                    ["light", "浅色"],
                    ["dark", "深色"],
                  ].map(([val, label]) => (
                    <button
                      key={val}
                      type="button"
                      role="radio"
                      aria-checked={p.theme === val}
                      aria-pressed={p.theme === val}
                      onClick={() => p.setTheme(val)}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </div>
            </div>
          </div>

          <div className="settings-group">
            <h3>图表与缠论显示</h3>
            <div className="settings-card">
              <div className="setting-row">
                <div className="setting-meta">
                  <span className="setting-title">算法风格</span>
                  <span className="setting-desc">
                    保守型严格按 chan.py 算法计算；积极型采用 CZSC 官方信号
                  </span>
                </div>
                <div className="segmented" role="radiogroup" aria-label="算法风格">
                  {[
                    ["chanpy", "保守型"],
                    ["czsc", "积极型"],
                  ].map(([val, label]) => (
                    <button
                      key={val}
                      type="button"
                      role="radio"
                      aria-checked={p.engine === val}
                      aria-pressed={p.engine === val}
                      onClick={() => p.setEngine(val as "chanpy" | "czsc")}
                    >
                      {label}
                    </button>
                  ))}
                </div>
              </div>
              <SwitchRow
                title="严格笔模式"
                desc={
                  p.engine === "chanpy"
                    ? "开启后使用 chan.py 严格笔（bi_strict=True）"
                    : "要求至少 7 根原始 K 线且顶底分型区间不重叠"
                }
                checked={p.strict}
                onChange={p.setStrict}
              />
              <div className="setting-row">
                <div className="setting-meta">
                  <span className="setting-title">叠加层与副图</span>
                  <span className="setting-desc">快捷开关主图结构与底部副图</span>
                </div>
                <div className="setting-chips">
                  <button
                    type="button"
                    aria-pressed={p.pen}
                    onClick={() => p.setPen(!p.pen)}
                  >
                    笔
                  </button>
                  <button
                    type="button"
                    aria-pressed={p.zone}
                    onClick={() => p.setZone(!p.zone)}
                  >
                    中枢
                  </button>
                  <button
                    type="button"
                    aria-pressed={p.labels}
                    onClick={() => p.setLabels(!p.labels)}
                  >
                    买卖点
                  </button>
                  <button
                    type="button"
                    aria-pressed={p.volume}
                    onClick={() => p.setVolume(!p.volume)}
                  >
                    成交量
                  </button>
                  <button
                    type="button"
                    aria-pressed={p.macd}
                    onClick={() => p.setMacd(!p.macd)}
                  >
                    MACD
                  </button>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>
  );
}
