//! Faithful 1:1 Rust port of Vespa314/chan.py (default CChanConfig):
//! KLine_Combiner -> CKLine_List -> CBiList -> CSegListChan -> CZSList -> CBSPointList.
//! No algorithmic alterations; only `bi_strict` varies between standard (`false`) and strict (`true`).
use super::{
    Candle, Point,
    chan::{Analysis, Pivot, Signal, Zone, build_alert},
};
use std::collections::HashMap;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum KDir {
    Up,
    Down,
    Combine,
    Included,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum FxType {
    Unknown,
    Top,
    Bottom,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum BiDir {
    Up,
    Down,
}

impl BiDir {
    fn revert(self) -> Self {
        match self {
            BiDir::Up => BiDir::Down,
            BiDir::Down => BiDir::Up,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
enum BspType {
    T1,
    T1P,
    T2,
    T2S,
    T3A,
    T3B,
}

impl BspType {
    fn as_str(self) -> &'static str {
        match self {
            BspType::T1 => "1",
            BspType::T1P => "1p",
            BspType::T2 => "2",
            BspType::T2S => "2s",
            BspType::T3A => "3a",
            BspType::T3B => "3b",
        }
    }
}

fn has_overlap(l1: f64, h1: f64, l2: f64, h2: f64, equal: bool) -> bool {
    if equal {
        h2 >= l1 && h1 >= l2
    } else {
        h2 > l1 && h1 > l2
    }
}

// ---------------------------------------------------------------------------
// Math/MACD.py
// ---------------------------------------------------------------------------

struct MacdItem {
    fast_ema: f64,
    slow_ema: f64,
    dea: f64,
    macd: f64,
}

fn calc_chanpy_macd(bars: &[Candle]) -> Vec<f64> {
    let mut info: Vec<MacdItem> = Vec::with_capacity(bars.len());
    let (fast, slow, signal) = (12.0, 26.0, 9.0);
    for b in bars {
        let v = b.close;
        if let Some(prev) = info.last() {
            let fast_ema = (2.0 * v + (fast - 1.0) * prev.fast_ema) / (fast + 1.0);
            let slow_ema = (2.0 * v + (slow - 1.0) * prev.slow_ema) / (slow + 1.0);
            let dif = fast_ema - slow_ema;
            let dea = (2.0 * dif + (signal - 1.0) * prev.dea) / (signal + 1.0);
            info.push(MacdItem {
                fast_ema,
                slow_ema,
                dea,
                macd: 2.0 * (dif - dea),
            });
        } else {
            info.push(MacdItem {
                fast_ema: v,
                slow_ema: v,
                dea: 0.0,
                macd: 0.0,
            });
        }
    }
    info.into_iter().map(|x| x.macd).collect()
}

// ---------------------------------------------------------------------------
// Combiner/KLine_Combiner.py + KLine/KLine.py
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct Klc {
    high: f64,
    low: f64,
    dir: KDir,
    fx: FxType,
    klus: Vec<usize>,
}

impl Klc {
    fn new(klu_idx: usize, bar: &Candle, dir: KDir) -> Self {
        Self {
            high: bar.high,
            low: bar.low,
            dir,
            fx: FxType::Unknown,
            klus: vec![klu_idx],
        }
    }

    fn test_combine(
        &self,
        item_high: f64,
        item_low: f64,
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) -> KDir {
        if self.high >= item_high && self.low <= item_low {
            return KDir::Combine;
        }
        if self.high <= item_high && self.low >= item_low {
            if allow_top_equal == Some(1) && self.high == item_high && self.low > item_low {
                return KDir::Down;
            } else if allow_top_equal == Some(-1) && self.low == item_low && self.high < item_high {
                return KDir::Up;
            }
            return if exclude_included {
                KDir::Included
            } else {
                KDir::Combine
            };
        }
        if self.high > item_high && self.low > item_low {
            return KDir::Down;
        }
        if self.high < item_high && self.low < item_low {
            return KDir::Up;
        }
        KDir::Combine
    }

    fn try_add(&mut self, klu_idx: usize, bar: &Candle) -> KDir {
        let d = self.test_combine(bar.high, bar.low, false, None);
        if d == KDir::Combine {
            self.klus.push(klu_idx);
            match self.dir {
                KDir::Up => {
                    if bar.high != bar.low || bar.high != self.high {
                        self.high = self.high.max(bar.high);
                        self.low = self.low.max(bar.low);
                    }
                }
                KDir::Down => {
                    if bar.high != bar.low || bar.low != self.low {
                        self.high = self.high.min(bar.high);
                        self.low = self.low.min(bar.low);
                    }
                }
                _ => {}
            }
        }
        d
    }

    fn get_peak_klu(&self, bars: &[Candle], is_high: bool) -> usize {
        for &i in self.klus.iter().rev() {
            if is_high {
                if bars[i].high == self.high {
                    return i;
                }
            } else if bars[i].low == self.low {
                return i;
            }
        }
        *self.klus.last().unwrap()
    }
}

fn update_klc_fx(klcs: &mut [Klc], idx: usize) {
    let pre_h = klcs[idx - 1].high;
    let pre_l = klcs[idx - 1].low;
    let cur_h = klcs[idx].high;
    let cur_l = klcs[idx].low;
    let nxt_h = klcs[idx + 1].high;
    let nxt_l = klcs[idx + 1].low;
    if pre_h < cur_h && nxt_h < cur_h && pre_l < cur_l && nxt_l < cur_l {
        klcs[idx].fx = FxType::Top;
    } else if pre_h > cur_h && nxt_h > cur_h && pre_l > cur_l && nxt_l > cur_l {
        klcs[idx].fx = FxType::Bottom;
    }
}

/// KLine.py `check_fx_valid` with default `FX_CHECK_METHOD.STRICT`.
fn check_fx_valid(klcs: &[Klc], i1: usize, i2: usize, for_virtual: bool) -> bool {
    if i1 == 0 || i1 + 1 >= klcs.len() || i2 == 0 || i2 <= i1 {
        return false;
    }
    let s = &klcs[i1];
    let item2 = &klcs[i2];
    match s.fx {
        FxType::Top => {
            if for_virtual && item2.dir != KDir::Down {
                return false;
            }
            let item2_high = if for_virtual {
                klcs[i2 - 1].high.max(item2.high)
            } else {
                if i2 + 1 >= klcs.len() {
                    return false;
                }
                klcs[i2 - 1].high.max(item2.high).max(klcs[i2 + 1].high)
            };
            let self_low = klcs[i1 - 1].low.min(s.low).min(klcs[i1 + 1].low);
            s.high > item2_high && item2.low < self_low
        }
        FxType::Bottom => {
            if for_virtual && item2.dir != KDir::Up {
                return false;
            }
            let item2_low = if for_virtual {
                klcs[i2 - 1].low.min(item2.low)
            } else {
                if i2 + 1 >= klcs.len() {
                    return false;
                }
                klcs[i2 - 1].low.min(item2.low).min(klcs[i2 + 1].low)
            };
            let cur_high = klcs[i1 - 1].high.max(s.high).max(klcs[i1 + 1].high);
            s.low < item2_low && item2.high > cur_high
        }
        FxType::Unknown => false,
    }
}

// ---------------------------------------------------------------------------
// Bi/Bi.py + Bi/BiList.py
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct Bi {
    begin_klc: usize,
    end_klc: usize,
    dir: BiDir,
    is_sure: bool,
    used_to_be_sure: bool,
    sure_end: Vec<usize>,
    seg_idx: Option<usize>,
    parent_seg: Option<usize>,
}

impl Bi {
    fn new(klcs: &[Klc], begin_klc: usize, end_klc: usize, is_sure: bool) -> Self {
        let dir = match klcs[begin_klc].fx {
            FxType::Bottom => BiDir::Up,
            FxType::Top => BiDir::Down,
            FxType::Unknown => unreachable!("bi begin_klc must be fx"),
        };
        Self {
            begin_klc,
            end_klc,
            dir,
            is_sure,
            used_to_be_sure: is_sure,
            sure_end: Vec::new(),
            seg_idx: None,
            parent_seg: None,
        }
    }

    fn is_up(&self) -> bool {
        self.dir == BiDir::Up
    }
    fn is_down(&self) -> bool {
        self.dir == BiDir::Down
    }
    fn is_used_to_be_sure(&self) -> bool {
        self.is_sure || self.used_to_be_sure
    }

    fn get_begin_val(&self, klcs: &[Klc]) -> f64 {
        if self.is_up() {
            klcs[self.begin_klc].low
        } else {
            klcs[self.begin_klc].high
        }
    }

    fn get_end_val(&self, klcs: &[Klc]) -> f64 {
        if self.is_up() {
            klcs[self.end_klc].high
        } else {
            klcs[self.end_klc].low
        }
    }

    fn high(&self, klcs: &[Klc]) -> f64 {
        if self.is_up() {
            klcs[self.end_klc].high
        } else {
            klcs[self.begin_klc].high
        }
    }

    fn low(&self, klcs: &[Klc]) -> f64 {
        if self.is_up() {
            klcs[self.begin_klc].low
        } else {
            klcs[self.end_klc].low
        }
    }

    fn amp(&self, klcs: &[Klc]) -> f64 {
        (self.get_end_val(klcs) - self.get_begin_val(klcs)).abs()
    }

    fn get_begin_klu(&self, klcs: &[Klc], bars: &[Candle]) -> usize {
        klcs[self.begin_klc].get_peak_klu(bars, !self.is_up())
    }

    fn get_end_klu(&self, klcs: &[Klc], bars: &[Candle]) -> usize {
        klcs[self.end_klc].get_peak_klu(bars, self.is_up())
    }

    /// Default `macd_algo = "peak"` -> `Cal_MACD_peak`
    fn cal_macd_peak(&self, klcs: &[Klc], macd: &[f64]) -> f64 {
        let mut peak = 1e-7_f64;
        for klc in &klcs[self.begin_klc..=self.end_klc] {
            for &ki in &klc.klus {
                let m = macd[ki];
                if m.abs() > peak && ((self.is_down() && m < 0.0) || (self.is_up() && m > 0.0)) {
                    peak = m.abs();
                }
            }
        }
        peak
    }

    fn update_virtual_end(&mut self, new_klc: usize) {
        self.sure_end.push(self.end_klc);
        self.end_klc = new_klc;
        self.used_to_be_sure = self.is_sure;
        self.is_sure = false;
    }

    fn restore_from_virtual_end(&mut self, sure_end: usize) {
        self.is_sure = true;
        self.used_to_be_sure = true;
        self.end_klc = sure_end;
        self.sure_end.clear();
    }
}

fn end_is_peak(klcs: &[Klc], last_end: usize, cur_end: usize) -> bool {
    match klcs[last_end].fx {
        FxType::Bottom => {
            let cmp_thred = klcs[cur_end].high;
            for klc in &klcs[last_end + 1..cur_end] {
                if klc.high > cmp_thred {
                    return false;
                }
            }
            true
        }
        FxType::Top => {
            let cmp_thred = klcs[cur_end].low;
            for klc in &klcs[last_end + 1..cur_end] {
                if klc.low < cmp_thred {
                    return false;
                }
            }
            true
        }
        FxType::Unknown => true,
    }
}

struct BiBuilder {
    is_strict: bool,
    bi_list: Vec<Bi>,
    last_end: Option<usize>,
    free_klc_lst: Vec<usize>,
}

impl BiBuilder {
    fn new(is_strict: bool) -> Self {
        Self {
            is_strict,
            bi_list: Vec::new(),
            last_end: None,
            free_klc_lst: Vec::new(),
        }
    }

    fn satisfy_bi_span(&self, klcs: &[Klc], klc_idx: usize, last_end: usize) -> bool {
        let bi_span = klc_idx.saturating_sub(last_end);
        if self.is_strict {
            return bi_span >= 4;
        }
        let mut unit_kl_cnt = 0usize;
        let mut tmp = last_end + 1;
        while tmp < klcs.len() {
            unit_kl_cnt += klcs[tmp].klus.len();
            if tmp + 1 >= klcs.len() {
                return false;
            }
            if tmp + 1 < klc_idx {
                tmp += 1;
            } else {
                break;
            }
        }
        bi_span >= 3 && unit_kl_cnt >= 3
    }

    fn can_make_bi(&self, klcs: &[Klc], klc_idx: usize, last_end: usize, for_virtual: bool) -> bool {
        if !self.satisfy_bi_span(klcs, klc_idx, last_end) {
            return false;
        }
        if !check_fx_valid(klcs, last_end, klc_idx, for_virtual) {
            return false;
        }
        // bi_end_is_peak = True
        if !end_is_peak(klcs, last_end, klc_idx) {
            return false;
        }
        true
    }

    fn add_new_bi(&mut self, klcs: &[Klc], pre_klc: usize, cur_klc: usize, is_sure: bool) {
        self.bi_list.push(Bi::new(klcs, pre_klc, cur_klc, is_sure));
    }

    fn try_create_first_bi(&mut self, klcs: &[Klc], klc_idx: usize) {
        for &exist_free in &self.free_klc_lst {
            if klcs[exist_free].fx == klcs[klc_idx].fx {
                continue;
            }
            if self.can_make_bi(klcs, klc_idx, exist_free, false) {
                self.add_new_bi(klcs, exist_free, klc_idx, true);
                self.last_end = Some(klc_idx);
                return;
            }
        }
        self.free_klc_lst.push(klc_idx);
        self.last_end = Some(klc_idx);
    }

    fn delete_virtual_bi(&mut self, klcs: &[Klc]) {
        if let Some(last) = self.bi_list.last()
            && !last.is_sure
        {
            let sure_end_list = last.sure_end.clone();
            if !sure_end_list.is_empty() {
                self.bi_list
                    .last_mut()
                    .unwrap()
                    .restore_from_virtual_end(sure_end_list[0]);
                self.last_end = Some(self.bi_list.last().unwrap().end_klc);
                for &se in &sure_end_list[1..] {
                    let le = self.last_end.unwrap();
                    self.add_new_bi(klcs, le, se, true);
                    self.last_end = Some(self.bi_list.last().unwrap().end_klc);
                }
            } else {
                self.bi_list.pop();
            }
        }
        self.last_end = self.bi_list.last().map(|b| b.end_klc);
    }

    fn try_update_end(&mut self, klcs: &[Klc], klc_idx: usize, for_virtual: bool) -> bool {
        let Some(last_bi) = self.bi_list.last_mut() else {
            return false;
        };
        let check_top = if for_virtual {
            klcs[klc_idx].dir == KDir::Up
        } else {
            klcs[klc_idx].fx == FxType::Top
        };
        let check_bottom = if for_virtual {
            klcs[klc_idx].dir == KDir::Down
        } else {
            klcs[klc_idx].fx == FxType::Bottom
        };
        let end_val = last_bi.get_end_val(klcs);
        if (last_bi.is_up() && check_top && klcs[klc_idx].high >= end_val)
            || (last_bi.is_down() && check_bottom && klcs[klc_idx].low <= end_val)
        {
            if for_virtual {
                last_bi.update_virtual_end(klc_idx);
            } else {
                last_bi.end_klc = klc_idx;
            }
            self.last_end = Some(klc_idx);
            true
        } else {
            false
        }
    }

    fn update_bi_sure(&mut self, klcs: &[Klc], klc_idx: usize) {
        self.delete_virtual_bi(klcs);
        if klcs[klc_idx].fx == FxType::Unknown {
            return;
        }
        if self.last_end.is_none() || self.bi_list.is_empty() {
            self.try_create_first_bi(klcs, klc_idx);
            return;
        }
        let le = self.last_end.unwrap();
        if klcs[klc_idx].fx == klcs[le].fx {
            self.try_update_end(klcs, klc_idx, false);
        } else if self.can_make_bi(klcs, klc_idx, le, false) {
            self.add_new_bi(klcs, le, klc_idx, true);
            self.last_end = Some(klc_idx);
        }
        // bi_allow_sub_peak = True -> can_update_peak is always False
    }

    fn try_add_virtual_bi(&mut self, klcs: &[Klc], klc_idx: usize) {
        if self.bi_list.is_empty() {
            return;
        }
        let last_end_klc = self.bi_list.last().unwrap().end_klc;
        if klc_idx == last_end_klc {
            return;
        }
        let last = self.bi_list.last().unwrap();
        if (last.is_up() && klcs[klc_idx].high >= klcs[last_end_klc].high)
            || (last.is_down() && klcs[klc_idx].low <= klcs[last_end_klc].low)
        {
            self.bi_list.last_mut().unwrap().update_virtual_end(klc_idx);
            return;
        }
        let mut tmp = klc_idx;
        while tmp > last_end_klc {
            if self.can_make_bi(klcs, tmp, last_end_klc, true) {
                let le = self.last_end.unwrap();
                self.add_new_bi(klcs, le, tmp, false);
                return;
            }
            tmp -= 1;
        }
    }
}

// ---------------------------------------------------------------------------
// Seg/Eigen.py + Seg/EigenFX.py
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct Eigen {
    high: f64,
    low: f64,
    dir: KDir,
    fx: FxType,
    gap: bool,
    lst: Vec<usize>, // bi indices
}

impl Eigen {
    fn new(bi_idx: usize, bis: &[Bi], klcs: &[Klc], dir: KDir) -> Self {
        Self {
            high: bis[bi_idx].high(klcs),
            low: bis[bi_idx].low(klcs),
            dir,
            fx: FxType::Unknown,
            gap: false,
            lst: vec![bi_idx],
        }
    }

    fn test_combine(
        &self,
        item_high: f64,
        item_low: f64,
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) -> KDir {
        if self.high >= item_high && self.low <= item_low {
            return KDir::Combine;
        }
        if self.high <= item_high && self.low >= item_low {
            if allow_top_equal == Some(1) && self.high == item_high && self.low > item_low {
                return KDir::Down;
            } else if allow_top_equal == Some(-1) && self.low == item_low && self.high < item_high {
                return KDir::Up;
            }
            return if exclude_included {
                KDir::Included
            } else {
                KDir::Combine
            };
        }
        if self.high > item_high && self.low > item_low {
            return KDir::Down;
        }
        if self.high < item_high && self.low < item_low {
            return KDir::Up;
        }
        KDir::Combine
    }

    fn try_add(
        &mut self,
        bi_idx: usize,
        bis: &[Bi],
        klcs: &[Klc],
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) -> KDir {
        let item_high = bis[bi_idx].high(klcs);
        let item_low = bis[bi_idx].low(klcs);
        let d = self.test_combine(item_high, item_low, exclude_included, allow_top_equal);
        if d == KDir::Combine {
            self.lst.push(bi_idx);
            match self.dir {
                KDir::Up => {
                    if item_high != item_low || item_high != self.high {
                        self.high = self.high.max(item_high);
                        self.low = self.low.max(item_low);
                    }
                }
                KDir::Down => {
                    if item_high != item_low || item_low != self.low {
                        self.high = self.high.min(item_high);
                        self.low = self.low.min(item_low);
                    }
                }
                _ => {}
            }
        }
        d
    }

    fn update_fx(
        &mut self,
        pre: &Eigen,
        next: &Eigen,
        exclude_included: bool,
        allow_top_equal: Option<i8>,
    ) {
        if exclude_included {
            if pre.high < self.high && next.high <= self.high && next.low < self.low {
                if allow_top_equal == Some(1) || next.high < self.high {
                    self.fx = FxType::Top;
                }
            } else if next.high > self.high && pre.low > self.low && next.low >= self.low {
                if allow_top_equal == Some(-1) || next.low > self.low {
                    self.fx = FxType::Bottom;
                }
            }
        } else if pre.high < self.high
            && next.high < self.high
            && pre.low < self.low
            && next.low < self.low
        {
            self.fx = FxType::Top;
        } else if pre.high > self.high
            && next.high > self.high
            && pre.low > self.low
            && next.low > self.low
        {
            self.fx = FxType::Bottom;
        }
        if (self.fx == FxType::Top && pre.high < self.low)
            || (self.fx == FxType::Bottom && pre.low > self.high)
        {
            self.gap = true;
        }
    }

    fn get_peak_bi_idx(&self, bis: &[Bi], klcs: &[Klc]) -> usize {
        let bi_dir = bis[self.lst[0]].dir;
        let is_high = bi_dir != BiDir::Up; // 下降线段 -> low, 上升线段 -> high
        for &bi_idx in self.lst.iter().rev() {
            if is_high {
                if bis[bi_idx].high(klcs) == self.high {
                    return bi_idx - 1;
                }
            } else if bis[bi_idx].low(klcs) == self.low {
                return bi_idx - 1;
            }
        }
        self.lst[0] - 1
    }
}

struct EigenFX {
    dir: BiDir,
    ele: [Option<Eigen>; 3],
    lst: Vec<usize>,
    exclude_included: bool,
    kl_dir: KDir,
    last_evidence_bi: Option<usize>,
    last_evidence_bi_is_sure: bool,
    actual_break_flag: bool,
}

impl EigenFX {
    fn new(dir: BiDir, exclude_included: bool) -> Self {
        Self {
            dir,
            ele: [None, None, None],
            lst: Vec::new(),
            exclude_included,
            kl_dir: if dir == BiDir::Up {
                KDir::Up
            } else {
                KDir::Down
            },
            last_evidence_bi: None,
            last_evidence_bi_is_sure: false,
            actual_break_flag: true,
        }
    }

    fn is_up(&self) -> bool {
        self.dir == BiDir::Up
    }
    fn is_down(&self) -> bool {
        self.dir == BiDir::Down
    }

    fn clear(&mut self) {
        self.ele = [None, None, None];
        self.lst.clear();
    }

    fn treat_first_ele(&mut self, bi_idx: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        self.ele[0] = Some(Eigen::new(bi_idx, bis, klcs, self.kl_dir));
        false
    }

    fn treat_second_ele(&mut self, bi_idx: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        let combine_dir = self.ele[0].as_mut().unwrap().try_add(
            bi_idx,
            bis,
            klcs,
            self.exclude_included,
            None,
        );
        if combine_dir != KDir::Combine {
            self.ele[1] = Some(Eigen::new(bi_idx, bis, klcs, self.kl_dir));
            let e0 = self.ele[0].as_ref().unwrap();
            let e1 = self.ele[1].as_ref().unwrap();
            if (self.is_up() && e1.high < e0.high) || (self.is_down() && e1.low > e0.low) {
                return self.reset(bis, klcs);
            }
        }
        false
    }

    fn treat_third_ele(&mut self, bi_idx: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        self.last_evidence_bi = Some(bi_idx);
        self.last_evidence_bi_is_sure = bis[bi_idx].is_used_to_be_sure();
        let allow_top_equal = if self.exclude_included {
            Some(if bis[bi_idx].is_down() { 1 } else { -1 })
        } else {
            None
        };
        let combine_dir = self.ele[1].as_mut().unwrap().try_add(
            bi_idx,
            bis,
            klcs,
            false,
            allow_top_equal,
        );
        if combine_dir == KDir::Combine {
            return false;
        }
        self.ele[2] = Some(Eigen::new(bi_idx, bis, klcs, combine_dir));
        if !self.actual_break(bis, klcs) {
            return self.reset(bis, klcs);
        }
        let e0 = self.ele[0].clone().unwrap();
        let e2 = self.ele[2].clone().unwrap();
        self.ele[1].as_mut().unwrap().update_fx(
            &e0,
            &e2,
            self.exclude_included,
            allow_top_equal,
        );
        let fx = self.ele[1].as_ref().unwrap().fx;
        let is_fx =
            (self.is_up() && fx == FxType::Top) || (self.is_down() && fx == FxType::Bottom);
        if is_fx {
            true
        } else {
            self.reset(bis, klcs)
        }
    }

    fn add(&mut self, bi_idx: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        self.lst.push(bi_idx);
        if self.ele[0].is_none() {
            self.treat_first_ele(bi_idx, bis, klcs)
        } else if self.ele[1].is_none() {
            self.treat_second_ele(bi_idx, bis, klcs)
        } else if self.ele[2].is_none() {
            self.treat_third_ele(bi_idx, bis, klcs)
        } else {
            false
        }
    }

    fn reset(&mut self, bis: &[Bi], klcs: &[Klc]) -> bool {
        let bi_tmp_list: Vec<usize> = self.lst[1..].to_vec();
        if self.exclude_included {
            self.clear();
            for bi_idx in bi_tmp_list {
                if self.add(bi_idx, bis, klcs) {
                    return true;
                }
            }
        } else {
            let ele2_begin_idx = self.ele[1].as_ref().unwrap().lst[0];
            self.ele[0] = self.ele[1].take();
            self.ele[1] = self.ele[2].take();
            self.ele[2] = None;
            self.lst = bi_tmp_list
                .into_iter()
                .filter(|&i| i >= ele2_begin_idx)
                .collect();
        }
        false
    }

    fn actual_break(&mut self, bis: &[Bi], klcs: &[Klc]) -> bool {
        if !self.exclude_included {
            return true;
        }
        let e1 = self.ele[1].as_ref().unwrap();
        let e2 = self.ele[2].as_ref().unwrap();
        let e1_last = *e1.lst.last().unwrap();
        if (self.is_up() && e2.low < bis[e1_last].low(klcs))
            || (self.is_down() && e2.high > bis[e1_last].high(klcs))
        {
            return true;
        }
        let ele2_bi = e2.lst[0];
        if ele2_bi + 2 < bis.len() {
            let n2 = ele2_bi + 2;
            if bis[ele2_bi].is_down() {
                if bis[n2].low(klcs) < bis[ele2_bi].low(klcs) {
                    self.last_evidence_bi = Some(n2);
                    self.last_evidence_bi_is_sure = bis[n2].is_used_to_be_sure();
                    return true;
                } else if !bis[n2].is_used_to_be_sure() || n2 + 1 >= bis.len() {
                    self.actual_break_flag = false;
                    return true;
                }
            } else if bis[ele2_bi].is_up() {
                if bis[n2].high(klcs) > bis[ele2_bi].high(klcs) {
                    self.last_evidence_bi = Some(n2);
                    self.last_evidence_bi_is_sure = bis[n2].is_used_to_be_sure();
                    return true;
                } else if !bis[n2].is_used_to_be_sure() || n2 + 1 >= bis.len() {
                    self.actual_break_flag = false;
                    return true;
                }
            }
        } else if ele2_bi + 1 < bis.len() {
            let n1 = ele2_bi + 1;
            if (self.is_up() && bis[n1].high(klcs) > e1.high)
                || (self.is_down() && bis[n1].low(klcs) < e1.low)
            {
                // fall through -> return false
            } else {
                self.actual_break_flag = false;
                return true;
            }
        } else {
            self.actual_break_flag = false;
            return true;
        }
        false
    }

    /// Returns `Some(true)` = True, `Some(false)` = False, `None` = None (reached end).
    fn can_be_end(&mut self, bis: &[Bi], klcs: &[Klc]) -> Option<bool> {
        let e1 = self.ele[1].as_ref().unwrap();
        if e1.gap {
            let end_bi_idx = self.get_peak_bi_idx(bis, klcs);
            self.find_revert_fx(bis, klcs, end_bi_idx + 2)
        } else if !self.actual_break_flag {
            None
        } else {
            Some(true)
        }
    }

    fn find_revert_fx(&mut self, bis: &[Bi], klcs: &[Klc], begin_idx: usize) -> Option<bool> {
        if begin_idx >= bis.len() {
            return None;
        }
        let first_bi_dir = bis[begin_idx].dir;
        let mut egien_fx = EigenFX::new(first_bi_dir.revert(), true);
        let mut idx = begin_idx;
        while idx < bis.len() {
            if egien_fx.add(idx, bis, klcs) {
                loop {
                    let mut test = egien_fx.can_be_end(bis, klcs);
                    if !egien_fx.actual_break_flag {
                        test = None;
                    }
                    if matches!(test, Some(true) | None) {
                        let e2_last = *egien_fx.ele[2].as_ref().unwrap().lst.last().unwrap();
                        self.last_evidence_bi = Some(e2_last);
                        if test == Some(true) {
                            self.last_evidence_bi_is_sure = bis[e2_last].is_used_to_be_sure()
                                && egien_fx.last_evidence_bi_is_sure;
                        }
                        return test;
                    } else if !egien_fx.reset(bis, klcs) {
                        break;
                    }
                }
            }
            idx += 2;
        }
        None
    }

    fn get_peak_bi_idx(&self, bis: &[Bi], klcs: &[Klc]) -> usize {
        self.ele[1].as_ref().unwrap().get_peak_bi_idx(bis, klcs)
    }

    fn all_bi_is_sure(&self, bis: &[Bi]) -> bool {
        self.lst.iter().all(|&i| bis[i].is_used_to_be_sure()) && self.last_evidence_bi_is_sure
    }
}

// ---------------------------------------------------------------------------
// Seg/Seg.py + Seg/SegListComm.py + Seg/SegListChan.py
// ---------------------------------------------------------------------------

struct Seg {
    idx: usize,
    start_bi: usize,
    end_bi: usize,
    is_sure: bool,
    dir: BiDir,
    zs_lst: Vec<usize>,
    bi_list: Vec<usize>,
}

impl Seg {
    fn try_new(
        idx: usize,
        start_bi: usize,
        end_bi: usize,
        mut is_sure: bool,
        seg_dir: Option<BiDir>,
        bis: &[Bi],
        klcs: &[Klc],
    ) -> Result<Self, ()> {
        let dir = seg_dir.unwrap_or(bis[end_bi].dir);
        if end_bi < start_bi + 2 {
            is_sure = false;
        }
        if is_sure {
            if dir == BiDir::Down {
                if bis[start_bi].get_begin_val(klcs) < bis[end_bi].get_end_val(klcs) {
                    return Err(());
                }
            } else if bis[start_bi].get_begin_val(klcs) > bis[end_bi].get_end_val(klcs) {
                return Err(());
            }
        }
        Ok(Self {
            idx,
            start_bi,
            end_bi,
            is_sure,
            dir,
            zs_lst: Vec::new(),
            bi_list: Vec::new(),
        })
    }

    fn get_first_multi_bi_zs(&self, zss: &[Zs]) -> Option<usize> {
        self.zs_lst
            .iter()
            .copied()
            .find(|&zi| !zss[zi].is_one_bi_zs())
    }

    fn get_multi_bi_zs_lst(&self, zss: &[Zs]) -> Vec<usize> {
        self.zs_lst
            .iter()
            .copied()
            .filter(|&zi| !zss[zi].is_one_bi_zs())
            .collect()
    }

    fn get_final_multi_bi_zs(&self, zss: &[Zs]) -> Option<usize> {
        self.zs_lst
            .iter()
            .rev()
            .copied()
            .find(|&zi| !zss[zi].is_one_bi_zs())
    }

    fn get_multi_bi_zs_cnt(&self, zss: &[Zs]) -> usize {
        self.zs_lst
            .iter()
            .filter(|&&zi| !zss[zi].is_one_bi_zs())
            .count()
    }
}

fn find_peak_bi(bi_indices: &[usize], bis: &[Bi], klcs: &[Klc], is_high: bool) -> Option<usize> {
    let mut peak_val = if is_high {
        f64::NEG_INFINITY
    } else {
        f64::INFINITY
    };
    let mut peak_bi = None;
    for &bi_idx in bi_indices {
        let bi = &bis[bi_idx];
        let val = bi.get_end_val(klcs);
        if (is_high && val >= peak_val && bi.is_up())
            || (!is_high && val <= peak_val && bi.is_down())
        {
            if bi_idx >= 2 {
                let pp_val = bis[bi_idx - 2].get_end_val(klcs);
                if (is_high && pp_val > val) || (!is_high && pp_val < val) {
                    continue;
                }
            }
            peak_val = val;
            peak_bi = Some(bi_idx);
        }
    }
    peak_bi
}

struct SegListChan {
    lst: Vec<Seg>,
}

impl SegListChan {
    fn new() -> Self {
        Self { lst: Vec::new() }
    }

    fn add_new_seg(
        &mut self,
        bis: &mut [Bi],
        klcs: &[Klc],
        end_bi_idx: usize,
        is_sure: bool,
        seg_dir: Option<BiDir>,
        split_first_seg: bool,
    ) -> bool {
        if self.lst.is_empty() && split_first_seg && end_bi_idx >= 3 {
            let rev_indices: Vec<usize> = (0..=end_bi_idx - 3).rev().collect();
            if let Some(peak_idx) = find_peak_bi(&rev_indices, bis, klcs, bis[end_bi_idx].is_down())
            {
                let peak = &bis[peak_idx];
                if (peak.is_down() && (peak.low(klcs) < bis[0].low(klcs) || peak_idx == 0))
                    || (peak.is_up() && (peak.high(klcs) > bis[0].high(klcs) || peak_idx == 0))
                {
                    let pdir = peak.dir;
                    self.add_new_seg(bis, klcs, peak_idx, false, Some(pdir), true);
                    self.add_new_seg(bis, klcs, end_bi_idx, false, None, true);
                    return true;
                }
            }
        }
        let bi1_idx = if self.lst.is_empty() {
            0
        } else {
            self.lst.last().unwrap().end_bi + 1
        };
        let seg_idx = self.lst.len();
        let Ok(mut seg) = Seg::try_new(seg_idx, bi1_idx, end_bi_idx, is_sure, seg_dir, bis, klcs)
        else {
            return false;
        };
        for bi_i in bi1_idx..=end_bi_idx {
            bis[bi_i].parent_seg = Some(seg_idx);
            seg.bi_list.push(bi_i);
        }
        self.lst.push(seg);
        true
    }

    fn cal_seg_sure(&mut self, bis: &mut [Bi], klcs: &[Klc], begin_idx: usize) {
        let mut up_eigen = EigenFX::new(BiDir::Up, true);
        let mut down_eigen = EigenFX::new(BiDir::Down, true);
        let mut last_seg_dir = self.lst.last().map(|s| s.dir);
        for bi_idx in begin_idx..bis.len() {
            let bi_dir = bis[bi_idx].dir;
            let mut fx_is_up: Option<bool> = None;
            if bi_dir == BiDir::Down && last_seg_dir != Some(BiDir::Up) {
                if up_eigen.add(bi_idx, bis, klcs) {
                    fx_is_up = Some(true);
                }
            } else if bi_dir == BiDir::Up
                && last_seg_dir != Some(BiDir::Down)
                && down_eigen.add(bi_idx, bis, klcs)
            {
                fx_is_up = Some(false);
            }
            if self.lst.is_empty() {
                if up_eigen.ele[1].is_some() && bi_dir == BiDir::Down {
                    last_seg_dir = Some(BiDir::Down);
                    down_eigen.clear();
                } else if down_eigen.ele[1].is_some() && bi_dir == BiDir::Up {
                    up_eigen.clear();
                    last_seg_dir = Some(BiDir::Up);
                }
                if up_eigen.ele[1].is_none()
                    && last_seg_dir == Some(BiDir::Down)
                    && bi_dir == BiDir::Down
                {
                    last_seg_dir = None;
                } else if down_eigen.ele[1].is_none()
                    && last_seg_dir == Some(BiDir::Up)
                    && bi_dir == BiDir::Up
                {
                    last_seg_dir = None;
                }
            }
            if let Some(is_up) = fx_is_up {
                let fx_eigen = if is_up {
                    &mut up_eigen
                } else {
                    &mut down_eigen
                };
                self.treat_fx_eigen(fx_eigen, bis, klcs);
                break;
            }
        }
    }

    fn treat_fx_eigen(&mut self, fx_eigen: &mut EigenFX, bis: &mut [Bi], klcs: &[Klc]) {
        let test = fx_eigen.can_be_end(bis, klcs);
        let end_bi_idx = fx_eigen.get_peak_bi_idx(bis, klcs);
        if matches!(test, Some(true) | None) {
            let is_true = test.is_some();
            let is_sure = is_true && fx_eigen.all_bi_is_sure(bis);
            if !self.add_new_seg(bis, klcs, end_bi_idx, is_sure, None, true) {
                self.cal_seg_sure(bis, klcs, end_bi_idx + 1);
                return;
            }
            if is_true {
                self.cal_seg_sure(bis, klcs, end_bi_idx + 1);
            }
        } else {
            let next_start = fx_eigen.lst[1];
            self.cal_seg_sure(bis, klcs, next_start);
        }
    }

    fn collect_left_as_seg(&mut self, bis: &mut [Bi], klcs: &[Klc]) {
        let last_bi = bis.len() - 1;
        let last_seg_end_bi = self.lst.last().unwrap().end_bi;
        if last_seg_end_bi + 1 >= bis.len() {
            return;
        }
        if bis[last_seg_end_bi].dir == bis[last_bi].dir {
            self.add_new_seg(bis, klcs, last_bi - 1, false, None, true);
        } else {
            self.add_new_seg(bis, klcs, last_bi, false, None, true);
        }
    }

    fn collect_first_seg(&mut self, bis: &mut [Bi], klcs: &[Klc]) {
        if bis.len() < 3 {
            return;
        }
        // left_method == PEAK
        let high = bis
            .iter()
            .map(|b| b.high(klcs))
            .fold(f64::NEG_INFINITY, f64::max);
        let low = bis
            .iter()
            .map(|b| b.low(klcs))
            .fold(f64::INFINITY, f64::min);
        let all_idx: Vec<usize> = (0..bis.len()).collect();
        if (high - bis[0].get_begin_val(klcs)).abs() >= (low - bis[0].get_begin_val(klcs)).abs() {
            if let Some(peak_idx) = find_peak_bi(&all_idx, bis, klcs, true) {
                self.add_new_seg(bis, klcs, peak_idx, false, Some(BiDir::Up), false);
            }
        } else if let Some(peak_idx) = find_peak_bi(&all_idx, bis, klcs, false) {
            self.add_new_seg(bis, klcs, peak_idx, false, Some(BiDir::Down), false);
        }
        if !self.lst.is_empty() {
            self.collect_left_as_seg(bis, klcs);
        }
    }

    fn collect_left_seg_peak_method(&mut self, last_seg_end_bi: usize, bis: &mut [Bi], klcs: &[Klc]) {
        let mut find_new_seg = false;
        let start = last_seg_end_bi + 3;
        if start < bis.len() {
            let slice: Vec<usize> = (start..bis.len()).collect();
            if bis[last_seg_end_bi].is_down() {
                if let Some(peak_idx) = find_peak_bi(&slice, bis, klcs, true)
                    && peak_idx >= last_seg_end_bi + 3
                {
                    self.add_new_seg(bis, klcs, peak_idx, false, Some(BiDir::Up), true);
                    find_new_seg = true;
                }
            } else if let Some(peak_idx) = find_peak_bi(&slice, bis, klcs, false)
                && peak_idx >= last_seg_end_bi + 3
            {
                self.add_new_seg(bis, klcs, peak_idx, false, Some(BiDir::Down), true);
                find_new_seg = true;
            }
        }
        let new_end = self.lst.last().unwrap().end_bi;
        if !find_new_seg {
            self.collect_left_as_seg(bis, klcs);
        } else {
            self.collect_left_seg_peak_method(new_end, bis, klcs);
        }
    }

    fn collect_segs(&mut self, bis: &mut [Bi], klcs: &[Klc]) {
        let last_bi = bis.len() - 1;
        let last_seg_end_bi = self.lst.last().unwrap().end_bi;
        if last_bi < last_seg_end_bi + 3 {
            return;
        }
        let slice: Vec<usize> = (last_seg_end_bi + 3..bis.len()).collect();
        if bis[last_seg_end_bi].is_down()
            && bis[last_bi].get_end_val(klcs) <= bis[last_seg_end_bi].get_end_val(klcs)
        {
            if let Some(peak_idx) = find_peak_bi(&slice, bis, klcs, true) {
                self.add_new_seg(bis, klcs, peak_idx, false, Some(BiDir::Up), true);
                self.collect_left_seg(bis, klcs);
            }
        } else if bis[last_seg_end_bi].is_up()
            && bis[last_bi].get_end_val(klcs) >= bis[last_seg_end_bi].get_end_val(klcs)
        {
            if let Some(peak_idx) = find_peak_bi(&slice, bis, klcs, false) {
                self.add_new_seg(bis, klcs, peak_idx, false, Some(BiDir::Down), true);
                self.collect_left_seg(bis, klcs);
            }
        } else {
            self.collect_left_seg_peak_method(last_seg_end_bi, bis, klcs);
        }
    }

    fn collect_left_seg(&mut self, bis: &mut [Bi], klcs: &[Klc]) {
        if self.lst.is_empty() {
            self.collect_first_seg(bis, klcs);
        } else {
            self.collect_segs(bis, klcs);
            if !bis.is_empty() && !self.lst.is_empty() {
                let last_seg = self.lst.last().unwrap();
                let seg_last_bi = *last_seg.bi_list.last().unwrap();
                if bis.len() - 1 > seg_last_bi + 2 && !last_seg.is_sure {
                    let removed = self.lst.pop().unwrap();
                    for bi_i in removed.bi_list {
                        bis[bi_i].parent_seg = None;
                    }
                    self.collect_left_seg(bis, klcs);
                }
            }
        }
    }

    fn update(&mut self, bis: &mut [Bi], klcs: &[Klc]) {
        self.cal_seg_sure(bis, klcs, 0);
        self.collect_left_seg(bis, klcs);
    }
}

fn assign_bi_seg_idx(bis: &mut [Bi], segs: &[Seg]) {
    if segs.is_empty() {
        for bi in bis {
            bi.seg_idx = Some(0);
        }
        return;
    }
    let mut seg_i = segs.len() - 1;
    for bi_idx in (0..bis.len()).rev() {
        if bi_idx > segs[seg_i].end_bi {
            bis[bi_idx].seg_idx = Some(segs[seg_i].idx + 1);
            continue;
        }
        while bi_idx < segs[seg_i].start_bi && seg_i > 0 {
            seg_i -= 1;
        }
        bis[bi_idx].seg_idx = Some(segs[seg_i].idx);
    }
}

// ---------------------------------------------------------------------------
// ZS/ZS.py + ZS/ZSList.py
// ---------------------------------------------------------------------------

#[derive(Clone)]
struct Zs {
    begin_klu: usize,
    end_klu: usize,
    begin_bi: usize,
    end_bi: usize,
    low: f64,
    high: f64,
    peak_low: f64,
    peak_high: f64,
    bi_in: Option<usize>,
    bi_out: Option<usize>,
    bi_lst: Vec<usize>,
}

impl Zs {
    fn new(lst: &[usize], bis: &[Bi], klcs: &[Klc], bars: &[Candle]) -> Self {
        let begin_bi = lst[0];
        let begin_klu = bis[begin_bi].get_begin_klu(klcs, bars);
        let low = lst
            .iter()
            .map(|&i| bis[i].low(klcs))
            .fold(f64::NEG_INFINITY, f64::max);
        let high = lst
            .iter()
            .map(|&i| bis[i].high(klcs))
            .fold(f64::INFINITY, f64::min);
        let mut zs = Self {
            begin_klu,
            end_klu: begin_klu,
            begin_bi,
            end_bi: begin_bi,
            low,
            high,
            peak_low: f64::INFINITY,
            peak_high: f64::NEG_INFINITY,
            bi_in: None,
            bi_out: None,
            bi_lst: Vec::new(),
        };
        for &item in lst {
            zs.update_zs_end(item, bis, klcs, bars);
        }
        zs
    }

    fn is_one_bi_zs(&self) -> bool {
        self.begin_bi == self.end_bi
    }

    fn update_zs_end(&mut self, item: usize, bis: &[Bi], klcs: &[Klc], bars: &[Candle]) {
        self.end_klu = bis[item].get_end_klu(klcs, bars);
        self.end_bi = item;
        if bis[item].low(klcs) < self.peak_low {
            self.peak_low = bis[item].low(klcs);
        }
        if bis[item].high(klcs) > self.peak_high {
            self.peak_high = bis[item].high(klcs);
        }
    }

    fn in_range(&self, item: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        has_overlap(
            self.low,
            self.high,
            bis[item].low(klcs),
            bis[item].high(klcs),
            false,
        )
    }

    fn try_add_to_end(&mut self, item: usize, bis: &[Bi], klcs: &[Klc], bars: &[Candle]) -> bool {
        if !self.in_range(item, bis, klcs) {
            return false;
        }
        if self.is_one_bi_zs() {
            let b0 = self.begin_bi;
            self.low = bis[b0].low(klcs).max(bis[item].low(klcs));
            self.high = bis[b0].high(klcs).min(bis[item].high(klcs));
        }
        self.update_zs_end(item, bis, klcs, bars);
        true
    }

    /// `combine_mode = "zs"`
    fn combine(&mut self, zs2: &Zs, bis: &[Bi]) -> bool {
        if zs2.is_one_bi_zs() {
            return false;
        }
        if bis[self.begin_bi].seg_idx != bis[zs2.begin_bi].seg_idx {
            return false;
        }
        if !has_overlap(self.low, self.high, zs2.low, zs2.high, true) {
            return false;
        }
        self.low = self.low.min(zs2.low);
        self.high = self.high.max(zs2.high);
        self.peak_low = self.peak_low.min(zs2.peak_low);
        self.peak_high = self.peak_high.max(zs2.peak_high);
        self.end_klu = zs2.end_klu;
        self.bi_out = zs2.bi_out;
        self.end_bi = zs2.end_bi;
        true
    }

    fn end_bi_break(&self, end_bi: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        (bis[end_bi].is_down() && bis[end_bi].low(klcs) < self.low)
            || (bis[end_bi].is_up() && bis[end_bi].high(klcs) > self.high)
    }

    /// Default `divergence_rate = inf` -> always passes if `end_bi_break` is true.
    fn is_divergence(&self, out_bi: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        self.end_bi_break(out_bi, bis, klcs)
    }

    fn out_bi_is_peak(&self, end_bi_idx: usize, bis: &[Bi], klcs: &[Klc]) -> bool {
        let Some(bi_out) = self.bi_out else {
            return false;
        };
        for &bi_idx in &self.bi_lst {
            if bi_idx > end_bi_idx {
                break;
            }
            if (bis[bi_out].is_down() && bis[bi_idx].low(klcs) < bis[bi_out].low(klcs))
                || (bis[bi_out].is_up() && bis[bi_idx].high(klcs) > bis[bi_out].high(klcs))
            {
                return false;
            }
        }
        true
    }
}

struct ZsList {
    zs_lst: Vec<Zs>,
    free_item_lst: Vec<usize>,
}

impl ZsList {
    fn new() -> Self {
        Self {
            zs_lst: Vec::new(),
            free_item_lst: Vec::new(),
        }
    }

    fn try_combine(&mut self, bis: &[Bi]) {
        while self.zs_lst.len() >= 2 {
            let last = self.zs_lst.last().unwrap().clone();
            let prev_idx = self.zs_lst.len() - 2;
            if self.zs_lst[prev_idx].combine(&last, bis) {
                self.zs_lst.pop();
            } else {
                break;
            }
        }
    }

    fn add_to_free_lst(&mut self, item: usize, bis: &[Bi], klcs: &[Klc], bars: &[Candle]) {
        if self.free_item_lst.last() == Some(&item) {
            self.free_item_lst.pop();
        }
        self.free_item_lst.push(item);
        // zs_algo = "normal", one_bi_zs = False
        if self.free_item_lst.len() < 2 {
            return;
        }
        let pair = &self.free_item_lst[self.free_item_lst.len() - 2..];
        let min_high = bis[pair[0]].high(klcs).min(bis[pair[1]].high(klcs));
        let max_low = bis[pair[0]].low(klcs).max(bis[pair[1]].low(klcs));
        if min_high > max_low {
            let res = Zs::new(pair, bis, klcs, bars);
            if res.begin_bi > 0 {
                self.zs_lst.push(res);
                self.free_item_lst.clear();
                self.try_combine(bis);
            }
        }
    }

    fn update(&mut self, bi: usize, bis: &[Bi], klcs: &[Klc], bars: &[Candle]) {
        if self.free_item_lst.is_empty()
            && let Some(last) = self.zs_lst.last_mut()
            && last.try_add_to_end(bi, bis, klcs, bars)
        {
            self.try_combine(bis);
            return;
        }
        self.add_to_free_lst(bi, bis, klcs, bars);
    }

    fn add_zs_from_bi_range(
        &mut self,
        start_bi: usize,
        end_bi_excl: usize,
        seg_dir: BiDir,
        bis: &[Bi],
        klcs: &[Klc],
        bars: &[Candle],
    ) {
        let mut deal_bi_cnt = 0usize;
        for bi in start_bi..end_bi_excl {
            if bis[bi].dir == seg_dir {
                continue;
            }
            if deal_bi_cnt < 1 {
                self.add_to_free_lst(bi, bis, klcs, bars);
                deal_bi_cnt += 1;
            } else {
                self.update(bi, bis, klcs, bars);
            }
        }
    }

    fn cal_bi_zs(&mut self, bis: &[Bi], segs: &[Seg], klcs: &[Klc], bars: &[Candle]) {
        for seg in segs {
            self.free_item_lst.clear();
            self.add_zs_from_bi_range(seg.start_bi, seg.end_bi + 1, seg.dir, bis, klcs, bars);
        }
        if let Some(last_seg) = segs.last() {
            self.free_item_lst.clear();
            self.add_zs_from_bi_range(
                last_seg.end_bi + 1,
                bis.len(),
                last_seg.dir.revert(),
                bis,
                klcs,
                bars,
            );
        }
    }
}

fn update_zs_in_seg(bis: &[Bi], segs: &mut [Seg], zss: &mut [Zs], klcs: &[Klc], bars: &[Candle]) {
    for seg in segs.iter_mut().rev() {
        seg.zs_lst.clear();
        let seg_start_klu = bis[seg.start_bi].get_begin_klu(klcs, bars);
        for zi in (0..zss.len()).rev() {
            if zss[zi].end_klu < seg_start_klu {
                break;
            }
            if seg.start_bi <= zss[zi].begin_bi && zss[zi].begin_bi <= seg.end_bi {
                seg.zs_lst.insert(0, zi);
            }
            let b0 = zss[zi].begin_bi;
            let b1 = zss[zi].end_bi;
            zss[zi].bi_in = Some(b0 - 1);
            if b1 + 1 < bis.len() {
                zss[zi].bi_out = Some(b1 + 1);
            }
            zss[zi].bi_lst = (b0..=b1).collect();
        }
    }
}

// ---------------------------------------------------------------------------
// BuySellPoint/BSPointList.py
// ---------------------------------------------------------------------------

struct Bsp {
    bi_idx: usize,
    is_buy: bool,
    types: Vec<BspType>,
}

struct BspList {
    flat: HashMap<usize, Bsp>,
    bsp1_set: HashMap<usize, bool>,
}

impl BspList {
    fn new() -> Self {
        Self {
            flat: HashMap::new(),
            bsp1_set: HashMap::new(),
        }
    }

    fn add_bs(&mut self, bs_type: BspType, bi_idx: usize, is_buy: bool, is_target_bsp: bool) {
        if let Some(exist) = self.flat.get_mut(&bi_idx) {
            exist.types.push(bs_type);
            return;
        }
        if is_target_bsp {
            self.flat.insert(
                bi_idx,
                Bsp {
                    bi_idx,
                    is_buy,
                    types: vec![bs_type],
                },
            );
        }
        if matches!(bs_type, BspType::T1 | BspType::T1P) {
            self.bsp1_set.insert(bi_idx, is_buy);
        }
    }

    fn cal(&mut self, bis: &[Bi], segs: &[Seg], zss: &[Zs], klcs: &[Klc], macd: &[f64]) {
        self.cal_seg_bs1point(segs, bis, zss, klcs, macd);
        self.cal_seg_bs2point(segs, bis, klcs);
        self.cal_seg_bs3point(segs, bis, zss, klcs);
    }

    fn cal_seg_bs1point(
        &mut self,
        segs: &[Seg],
        bis: &[Bi],
        zss: &[Zs],
        klcs: &[Klc],
        macd: &[f64],
    ) {
        for seg in segs {
            // bsp1_only_multibi_zs = True, min_zs_cnt = 1
            let zs_cnt = seg.get_multi_bi_zs_cnt(zss);
            let is_target_bsp = zs_cnt >= 1;
            let use_zs_bsp1 = if let Some(&last_zi) = seg.zs_lst.last() {
                let lz = &zss[last_zi];
                !lz.is_one_bi_zs()
                    && (lz.bi_out.is_some_and(|o| o >= seg.end_bi)
                        || lz.bi_lst.last().is_some_and(|&l| l >= seg.end_bi))
                    && lz.bi_in.is_some_and(|bi_in| seg.end_bi > bi_in + 2)
            } else {
                false
            };
            if use_zs_bsp1 {
                self.treat_bsp1(seg, bis, zss, klcs, is_target_bsp);
            } else {
                self.treat_pz_bsp1(seg, bis, klcs, macd, is_target_bsp);
            }
        }
    }

    fn treat_bsp1(
        &mut self,
        seg: &Seg,
        bis: &[Bi],
        zss: &[Zs],
        klcs: &[Klc],
        mut is_target_bsp: bool,
    ) {
        let last_zs = &zss[*seg.zs_lst.last().unwrap()];
        // bs1_peak = True
        if !last_zs.out_bi_is_peak(seg.end_bi, bis, klcs) {
            is_target_bsp = false;
        }
        if !last_zs.is_divergence(seg.end_bi, bis, klcs) {
            is_target_bsp = false;
        }
        self.add_bs(
            BspType::T1,
            seg.end_bi,
            bis[seg.end_bi].is_down(),
            is_target_bsp,
        );
    }

    fn treat_pz_bsp1(
        &mut self,
        seg: &Seg,
        bis: &[Bi],
        klcs: &[Klc],
        macd: &[f64],
        is_target_bsp: bool,
    ) {
        let last_bi = seg.end_bi;
        // Python: pre_bi = bi_list[last_bi.idx - 2] (negative indexing wraps in Python!)
        let pre_bi = if last_bi >= 2 {
            last_bi - 2
        } else {
            bis.len() + last_bi - 2
        };
        if pre_bi >= bis.len() {
            return;
        }
        if bis[last_bi].seg_idx != bis[pre_bi].seg_idx {
            return;
        }
        if bis[last_bi].dir != seg.dir {
            return;
        }
        if bis[last_bi].is_down() && bis[last_bi].low(klcs) > bis[pre_bi].low(klcs) {
            return;
        }
        if bis[last_bi].is_up() && bis[last_bi].high(klcs) < bis[pre_bi].high(klcs) {
            return;
        }
        // divergence_rate = inf -> out_metric <= inf * in_metric is always true (in_metric >= 1e-7)
        let _in_m = bis[pre_bi].cal_macd_peak(klcs, macd);
        let _out_m = bis[last_bi].cal_macd_peak(klcs, macd);
        self.add_bs(
            BspType::T1P,
            last_bi,
            bis[last_bi].is_down(),
            is_target_bsp,
        );
    }

    fn cal_seg_bs2point(&mut self, segs: &[Seg], bis: &[Bi], klcs: &[Klc]) {
        const MAX_BS2_RATE: f64 = 0.9999;
        for seg in segs {
            let (bsp1_bi, break_bi, bsp2_bi) = if segs.len() > 1 {
                let b1 = seg.end_bi;
                if b1 + 2 >= bis.len() {
                    continue;
                }
                (Some(b1), b1 + 1, b1 + 2)
            } else {
                if bis.len() <= 1 {
                    continue;
                }
                (None, 0, 1)
            };
            // bsp2_follow_1 = True
            if bsp1_bi.is_none_or(|b1| !self.flat.contains_key(&b1)) {
                continue;
            }
            let retrace_rate = bis[bsp2_bi].amp(klcs) / bis[break_bi].amp(klcs);
            if retrace_rate <= MAX_BS2_RATE {
                self.add_bs(BspType::T2, bsp2_bi, bis[bsp2_bi].is_down(), true);
            }
            // bsp2s_follow_2 = False -> always check treat_bsp2s
            self.treat_bsp2s(segs, bis, bsp2_bi, break_bi, klcs);
        }
    }

    fn treat_bsp2s(
        &mut self,
        segs: &[Seg],
        bis: &[Bi],
        bsp2_bi: usize,
        break_bi: usize,
        klcs: &[Klc],
    ) {
        const MAX_BS2_RATE: f64 = 0.9999;
        let mut bias = 2usize;
        let mut lo = 0.0_f64;
        let mut hi = 0.0_f64;
        while bsp2_bi + bias < bis.len() {
            let bsp2s_bi = bsp2_bi + bias;
            let s2s = bis[bsp2s_bi].seg_idx.unwrap();
            let s2 = bis[bsp2_bi].seg_idx.unwrap();
            if s2s != s2 && (s2s + 1 < segs.len() || s2s >= s2 + 2 || segs[s2].is_sure) {
                break;
            }
            if bias == 2 {
                if !has_overlap(
                    bis[bsp2_bi].low(klcs),
                    bis[bsp2_bi].high(klcs),
                    bis[bsp2s_bi].low(klcs),
                    bis[bsp2s_bi].high(klcs),
                    false,
                ) {
                    break;
                }
                lo = bis[bsp2_bi].low(klcs).max(bis[bsp2s_bi].low(klcs));
                hi = bis[bsp2_bi].high(klcs).min(bis[bsp2s_bi].high(klcs));
            } else if !has_overlap(
                lo,
                hi,
                bis[bsp2s_bi].low(klcs),
                bis[bsp2s_bi].high(klcs),
                false,
            ) {
                break;
            }
            let breaks = (bis[bsp2s_bi].is_down()
                && bis[bsp2s_bi].low(klcs) < bis[break_bi].low(klcs))
                || (bis[bsp2s_bi].is_up()
                    && bis[bsp2s_bi].high(klcs) > bis[break_bi].high(klcs));
            if breaks {
                break;
            }
            let retrace_rate = (bis[bsp2s_bi].get_end_val(klcs) - bis[break_bi].get_end_val(klcs))
                .abs()
                / bis[break_bi].amp(klcs);
            if retrace_rate > MAX_BS2_RATE {
                break;
            }
            self.add_bs(BspType::T2S, bsp2s_bi, bis[bsp2s_bi].is_down(), true);
            bias += 2;
        }
    }

    fn cal_seg_bs3point(&mut self, segs: &[Seg], bis: &[Bi], zss: &[Zs], klcs: &[Klc]) {
        for (si, seg) in segs.iter().enumerate() {
            let (bsp1_bi, next_seg_idx, next_seg) = if segs.len() > 1 {
                (
                    Some(seg.end_bi),
                    seg.idx + 1,
                    if si + 1 < segs.len() {
                        Some(&segs[si + 1])
                    } else {
                        None
                    },
                )
            } else {
                (None, seg.idx, Some(seg))
            };
            // bsp3_follow_1 = True
            if bsp1_bi.is_none_or(|b1| !self.flat.contains_key(&b1)) {
                continue;
            }
            if let Some(ns) = next_seg {
                self.treat_bsp3_after(segs, ns, bis, zss, klcs, next_seg_idx);
            }
            self.treat_bsp3_before(segs, seg, next_seg, bsp1_bi, bis, zss, klcs, next_seg_idx);
        }
    }

    fn treat_bsp3_after(
        &mut self,
        segs: &[Seg],
        next_seg: &Seg,
        bis: &[Bi],
        zss: &[Zs],
        klcs: &[Klc],
        next_seg_idx: usize,
    ) {
        if next_seg.get_first_multi_bi_zs(zss).is_none() {
            return;
        }
        // bsp3a_max_zs_cnt = 1, strict_bsp3 = False, bsp3_peak = False
        for (zs_idx, zi) in next_seg.get_multi_bi_zs_lst(zss).into_iter().enumerate() {
            if zs_idx >= 1 {
                break;
            }
            let zs = &zss[zi];
            let Some(bi_out) = zs.bi_out else {
                break;
            };
            if bi_out + 1 >= bis.len() {
                break;
            }
            let bsp3_bi = bi_out + 1;
            match bis[bsp3_bi].parent_seg {
                None => {
                    if next_seg.idx + 1 != segs.len() {
                        break;
                    }
                }
                Some(pseg_idx) if pseg_idx != next_seg.idx => {
                    if segs[pseg_idx].bi_list.len() >= 3 {
                        break;
                    }
                }
                _ => {}
            }
            if bis[bsp3_bi].dir == next_seg.dir {
                break;
            }
            if bis[bsp3_bi].seg_idx != Some(next_seg_idx) && next_seg_idx + 2 < segs.len() {
                break;
            }
            if bsp3_back2zs(&bis[bsp3_bi], zs, klcs) {
                continue;
            }
            self.add_bs(BspType::T3A, bsp3_bi, bis[bsp3_bi].is_down(), true);
        }
    }

    fn treat_bsp3_before(
        &mut self,
        segs: &[Seg],
        seg: &Seg,
        next_seg: Option<&Seg>,
        bsp1_bi: Option<usize>,
        bis: &[Bi],
        zss: &[Zs],
        klcs: &[Klc],
        next_seg_idx: usize,
    ) {
        let Some(cmp_zi) = seg.get_final_multi_bi_zs(zss) else {
            return;
        };
        let Some(b1_idx) = bsp1_bi else {
            return;
        };
        let cmp_zs = &zss[cmp_zi];
        let end_bi_idx = cal_bsp3_bi_end_idx(next_seg, segs, zss);
        let mut bi_idx = b1_idx + 2;
        while bi_idx < bis.len() {
            if bi_idx > end_bi_idx {
                break;
            }
            let s_idx = bis[bi_idx].seg_idx.unwrap();
            if s_idx != next_seg_idx && s_idx + 1 < segs.len() {
                break;
            }
            if bsp3_back2zs(&bis[bi_idx], cmp_zs, klcs) {
                bi_idx += 2;
                continue;
            }
            self.add_bs(BspType::T3B, bi_idx, bis[bi_idx].is_down(), true);
            break;
        }
    }
}

fn bsp3_back2zs(bi: &Bi, zs: &Zs, klcs: &[Klc]) -> bool {
    (bi.is_down() && bi.low(klcs) < zs.high) || (bi.is_up() && bi.high(klcs) > zs.low)
}

fn cal_bsp3_bi_end_idx(seg: Option<&Seg>, segs: &[Seg], zss: &[Zs]) -> usize {
    let Some(s) = seg else {
        return usize::MAX;
    };
    let has_next = s.idx + 1 < segs.len();
    if s.get_multi_bi_zs_cnt(zss) == 0 && !has_next {
        return usize::MAX;
    }
    let mut end_bi_idx = s.end_bi.saturating_sub(1);
    for &zi in &s.zs_lst {
        if zss[zi].is_one_bi_zs() {
            continue;
        }
        if let Some(out) = zss[zi].bi_out {
            end_bi_idx = out;
            break;
        }
    }
    end_bi_idx
}

// ---------------------------------------------------------------------------
// Public entry point
// ---------------------------------------------------------------------------

pub(super) fn analyze(bars: &[Candle], is_strict: bool) -> Analysis {
    if bars.is_empty() {
        return Analysis {
            pivots: Vec::new(),
            zones: Vec::new(),
            signals: Vec::new(),
            alert: None,
            provisional: false,
        };
    }

    let macd = calc_chanpy_macd(bars);

    // 1. KLine combining & BiList sure updates (exact CKLine_List.add_single_klu)
    let mut klcs: Vec<Klc> = Vec::with_capacity(bars.len());
    let mut bi_builder = BiBuilder::new(is_strict);

    for (i, bar) in bars.iter().enumerate() {
        if klcs.is_empty() {
            klcs.push(Klc::new(i, bar, KDir::Up));
        } else {
            let d = klcs.last_mut().unwrap().try_add(i, bar);
            if d != KDir::Combine {
                klcs.push(Klc::new(i, bar, d));
                if klcs.len() >= 3 {
                    let mid = klcs.len() - 2;
                    update_klc_fx(&mut klcs, mid);
                }
                let mid = klcs.len() - 2;
                bi_builder.update_bi_sure(&klcs, mid);
            }
        }
    }

    // 2. cal_seg_and_zs (trigger_step = False)
    if let Some(last_klc) = klcs.len().checked_sub(1) {
        bi_builder.try_add_virtual_bi(&klcs, last_klc);
    }

    let mut bis = bi_builder.bi_list;
    let mut seg_list = SegListChan::new();
    if !bis.is_empty() {
        seg_list.update(&mut bis, &klcs);
        assign_bi_seg_idx(&mut bis, &seg_list.lst);
    }

    let mut zs_list = ZsList::new();
    if !bis.is_empty() {
        zs_list.cal_bi_zs(&bis, &seg_list.lst, &klcs, bars);
        update_zs_in_seg(&bis, &mut seg_list.lst, &mut zs_list.zs_lst, &klcs, bars);
    }

    let mut bsp_list = BspList::new();
    if !bis.is_empty() {
        bsp_list.cal(&bis, &seg_list.lst, &zs_list.zs_lst, &klcs, &macd);
    }

    // 3. Map to MantaStock Analysis struct
    let provisional = bis.last().is_some_and(|b| !b.is_sure);
    let mut p: Vec<Pivot> = Vec::new();
    if let Some(first) = bis.first() {
        let ki = first.get_begin_klu(&klcs, bars);
        p.push(Pivot {
            i: ki,
            price: first.get_begin_val(&klcs),
            top: first.is_down(),
        });
    }
    for bi in &bis {
        let ki = bi.get_end_klu(&klcs, bars);
        p.push(Pivot {
            i: ki,
            price: bi.get_end_val(&klcs),
            top: bi.is_up(),
        });
    }
    let pivots: Vec<Point> = p.iter().map(|v| (bars[v.i].timestamp, v.price)).collect();

    let zones: Vec<(Point, Point)> = zs_list
        .zs_lst
        .iter()
        .map(|zs| {
            (
                (bars[zs.begin_klu].timestamp, zs.low),
                (bars[zs.end_klu].timestamp, zs.high),
            )
        })
        .collect();

    let latest_zone = zs_list.zs_lst.last().map(|zs| Zone {
        start: zs.begin_bi,
        low: zs.low,
        high: zs.high,
    });

    let mut sorted_bsps: Vec<&Bsp> = bsp_list.flat.values().collect();
    sorted_bsps.sort_by_key(|b| b.bi_idx);
    let signals: Vec<Signal> = sorted_bsps
        .into_iter()
        .map(|b| {
            let bi = &bis[b.bi_idx];
            let klu = bi.get_end_klu(&klcs, bars);
            let val = bi.get_end_val(&klcs);
            let types_str = b
                .types
                .iter()
                .map(|t| t.as_str())
                .collect::<Vec<_>>()
                .join(",");
            let suffix = if b.is_buy { "买" } else { "卖" };
            Signal {
                point: (bars[klu].timestamp, val),
                kind: format!("{types_str}{suffix}"),
                buy: b.is_buy,
            }
        })
        .collect();

    let alert = build_alert(bars, &p, latest_zone.as_ref(), &macd, &signals);
    Analysis {
        pivots,
        zones,
        signals,
        alert,
        provisional,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn empty_and_short_bars_do_not_panic() {
        let a = analyze(&[], false);
        assert!(a.pivots.is_empty() && a.zones.is_empty() && a.signals.is_empty());
        let one = [Candle {
            timestamp: 1,
            open: 10.0,
            high: 11.0,
            low: 9.0,
            close: 10.5,
            volume: 100.0,
        }];
        let b = analyze(&one, true);
        assert!(b.pivots.is_empty());
    }

    #[test]
    #[ignore = "requires /tmp/chanpy_oracle.json from Python chan.py"]
    fn matches_python_chanpy_oracle() {
        let text = std::fs::read_to_string("/tmp/chanpy_oracle.json").unwrap();
        let cases: serde_json::Value = serde_json::from_str(&text).unwrap();
        for case in cases.as_array().unwrap() {
            let code = case["code"].as_str().unwrap();
            let strict = case["strict"].as_bool().unwrap();
            let bars: Vec<Candle> = case["bars"]
                .as_array()
                .unwrap()
                .iter()
                .map(|b| Candle {
                    timestamp: b["timestamp"].as_i64().unwrap(),
                    open: b["open"].as_f64().unwrap(),
                    close: b["close"].as_f64().unwrap(),
                    high: b["high"].as_f64().unwrap(),
                    low: b["low"].as_f64().unwrap(),
                    volume: b["volume"].as_f64().unwrap(),
                })
                .collect();
            let got = analyze(&bars, strict);

            let exp_pivots: Vec<(i64, f64)> = case["pivots"]
                .as_array()
                .unwrap()
                .iter()
                .map(|p| (p[0].as_i64().unwrap(), p[1].as_f64().unwrap()))
                .collect();
            assert_eq!(
                got.pivots.len(),
                exp_pivots.len(),
                "{code} strict={strict} pivots len mismatch: got={} exp={}",
                got.pivots.len(),
                exp_pivots.len()
            );
            for (i, (g, e)) in got.pivots.iter().zip(&exp_pivots).enumerate() {
                assert_eq!(g.0, e.0, "{code} strict={strict} pivot[{i}] ts mismatch");
                assert!((g.1 - e.1).abs() < 1e-9, "{code} strict={strict} pivot[{i}] price mismatch: {} vs {}", g.1, e.1);
            }

            let exp_zones: Vec<((i64, f64), (i64, f64))> = case["zones"]
                .as_array()
                .unwrap()
                .iter()
                .map(|z| {
                    (
                        (z[0][0].as_i64().unwrap(), z[0][1].as_f64().unwrap()),
                        (z[1][0].as_i64().unwrap(), z[1][1].as_f64().unwrap()),
                    )
                })
                .collect();
            assert_eq!(
                got.zones.len(),
                exp_zones.len(),
                "{code} strict={strict} zones len mismatch"
            );
            for (i, (g, e)) in got.zones.iter().zip(&exp_zones).enumerate() {
                assert_eq!(g.0.0, e.0.0, "{code} strict={strict} zone[{i}] start ts");
                assert_eq!(g.1.0, e.1.0, "{code} strict={strict} zone[{i}] end ts");
                assert!((g.0.1 - e.0.1).abs() < 1e-9, "{code} strict={strict} zone[{i}] low");
                assert!((g.1.1 - e.1.1).abs() < 1e-9, "{code} strict={strict} zone[{i}] high");
            }

            let exp_bsps: Vec<(i64, f64, bool, String)> = case["bsps"]
                .as_array()
                .unwrap()
                .iter()
                .map(|s| {
                    (
                        s["ts"].as_i64().unwrap(),
                        s["price"].as_f64().unwrap(),
                        s["buy"].as_bool().unwrap(),
                        s["kind"].as_str().unwrap().to_string(),
                    )
                })
                .collect();
            let got_bsps: Vec<(i64, f64, bool, String)> = got
                .signals
                .iter()
                .map(|s| (s.point.0, s.point.1, s.buy, s.kind.clone()))
                .collect();
            assert_eq!(
                got_bsps.len(),
                exp_bsps.len(),
                "{code} strict={strict} bsps len mismatch:\ngot={got_bsps:?}\nexp={exp_bsps:?}"
            );
            for (i, (g, e)) in got_bsps.iter().zip(&exp_bsps).enumerate() {
                assert_eq!(g.0, e.0, "{code} strict={strict} bsp[{i}] ts");
                assert!((g.1 - e.1).abs() < 1e-9, "{code} strict={strict} bsp[{i}] price");
                assert_eq!(g.2, e.2, "{code} strict={strict} bsp[{i}] buy");
                assert_eq!(g.3, e.3, "{code} strict={strict} bsp[{i}] kind");
            }
            assert_eq!(got.provisional, case["provisional"].as_bool().unwrap());
            println!("EXACT MATCH: {code} strict={strict} (pivots={}, zones={}, bsps={})", got.pivots.len(), got.zones.len(), got.signals.len());
        }
    }
}
