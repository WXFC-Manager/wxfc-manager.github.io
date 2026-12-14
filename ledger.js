// 엑셀 장부(기존 '지출입내역서' 양식) 만들기 — 외부 프로그램 없이 .xlsx 를 직접 만든다
// 시트: YY년회비 · YY년01~12월_지출입 · 연간결산
(function(){
  // ── ZIP (압축 없이 저장) ──
  const CRC = (() => { const t = new Uint32Array(256); for(let n = 0; n < 256; n++){ let c = n; for(let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1; t[n] = c >>> 0 } return t })();
  const crc32 = b => { let c = 0xFFFFFFFF; for(let i = 0; i < b.length; i++) c = CRC[(c ^ b[i]) & 255] ^ (c >>> 8); return (c ^ 0xFFFFFFFF) >>> 0 };
  function zip(files){
    const enc = new TextEncoder(), parts = [], cent = []; let off = 0;
    for(const [name, text] of files){
      const nb = enc.encode(name), data = enc.encode(text), c = crc32(data);
      const h = new DataView(new ArrayBuffer(30)); h.setUint32(0, 0x04034b50, true); h.setUint16(4, 20, true); h.setUint16(6, 0x0800, true);
      h.setUint32(14, c, true); h.setUint32(18, data.length, true); h.setUint32(22, data.length, true); h.setUint16(26, nb.length, true);
      parts.push(new Uint8Array(h.buffer), nb, data);
      const d = new DataView(new ArrayBuffer(46)); d.setUint32(0, 0x02014b50, true); d.setUint16(4, 20, true); d.setUint16(6, 20, true); d.setUint16(8, 0x0800, true);
      d.setUint32(16, c, true); d.setUint32(20, data.length, true); d.setUint32(24, data.length, true); d.setUint16(28, nb.length, true); d.setUint32(42, off, true);
      cent.push(new Uint8Array(d.buffer), nb); off += 30 + nb.length + data.length;
    }
    const csize = cent.reduce((a, x) => a + x.length, 0), e = new DataView(new ArrayBuffer(22));
    e.setUint32(0, 0x06054b50, true); e.setUint16(8, files.length, true); e.setUint16(10, files.length, true); e.setUint32(12, csize, true); e.setUint32(16, off, true);
    const all = [...parts, ...cent, new Uint8Array(e.buffer)], out = new Uint8Array(all.reduce((a, x) => a + x.length, 0)); let p = 0;
    for(const x of all){ out.set(x, p); p += x.length } return out;
  }
  // ── 스타일 번호 (styles.xml 의 cellXfs 순서) ──
  const S = { n:0, b:1, h:2, num:3, title:4, bb:5, staff:6, mem:7, left:8, numLeft:9, c:10, tot:11, txtL:12, numB:13, sec:14, sub:15 };
  const styles = `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<numFmts count="1"><numFmt numFmtId="164" formatCode="#,##0.##;-#,##0.##;&quot;-&quot;"/></numFmts>
<fonts count="4"><font><sz val="10"/><name val="맑은 고딕"/></font><font><b/><sz val="10"/><name val="맑은 고딕"/></font><font><b/><sz val="16"/><name val="맑은 고딕"/></font><font><b/><sz val="12"/><name val="맑은 고딕"/></font></fonts>
<fills count="7"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFD9E1F2"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFFFF2CC"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFE2EFDA"/></patternFill></fill><fill><patternFill patternType="solid"><fgColor rgb="FFA6A6A6"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFF2F2F2"/></patternFill></fill></fills>
<borders count="2"><border/><border><left style="thin"/><right style="thin"/><top style="thin"/><bottom style="thin"/><diagonal/></border></borders>
<cellStyleXfs count="1"><xf/></cellStyleXfs>
<cellXfs count="16">
<xf/>
<xf borderId="1" applyBorder="1"><alignment vertical="center"/></xf>
<xf fontId="1" fillId="2" borderId="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf>
<xf numFmtId="164" borderId="1" applyNumberFormat="1" applyBorder="1"/>
<xf fontId="2" applyFont="1"/>
<xf fontId="1" borderId="1" applyFont="1" applyBorder="1"/>
<xf fontId="1" fillId="3" borderId="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf fontId="1" fillId="4" borderId="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf fillId="5" borderId="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf numFmtId="164" fillId="5" borderId="1" applyNumberFormat="1" applyFill="1" applyBorder="1"/>
<xf borderId="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center"/></xf>
<xf numFmtId="164" fontId="1" fillId="6" borderId="1" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1"/>
<xf borderId="1" applyBorder="1" applyAlignment="1"><alignment wrapText="1" vertical="center"/></xf>
<xf numFmtId="164" fontId="1" borderId="1" applyNumberFormat="1" applyFont="1" applyBorder="1"/>
<xf fontId="3" applyFont="1"/>
<xf fontId="1" fillId="6" borderId="1" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment horizontal="center"/></xf>
</cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>`;
  const esc = s => String(s).replace(/[&<>"]/g, c => ({ '&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;' }[c])).replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F]/g, '');
  const col = n => { let s = ''; n++; while(n){ const m = (n - 1) % 26; s = String.fromCharCode(65 + m) + s; n = (n - m - 1) / 26 } return s };
  // rows: [[cell...]] · cell = 값 또는 {v, s} 또는 {f:'수식', s}
  function sheetXml(sh){
    const rows = sh.rows.map((r, ri) => r ? `<row r="${ri + 1}">${r.map((c, ci) => {
      if(c == null || c === '') return ''; const o = typeof c == 'object' ? c : { v: c }, s = o.s != null ? ` s="${o.s}"` : '', ref = col(ci) + (ri + 1);
      if(o.f) return `<c r="${ref}"${s}><f>${esc(o.f)}</f>${typeof o.v == 'number' ? `<v>${o.v}</v>` : ''}</c>`;
      if(o.v == null || o.v === '') return s ? `<c r="${ref}"${s}/>` : '';
      return typeof o.v == 'number' ? `<c r="${ref}"${s}><v>${o.v}</v></c>` : `<c r="${ref}"${s} t="inlineStr"><is><t xml:space="preserve">${esc(o.v)}</t></is></c>`;
    }).join('')}</row>` : '').join('');
    return `<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><sheetViews><sheetView workbookViewId="0"${sh.freeze ? '' : ''}/></sheetViews>
<cols>${sh.cols.map((w, i) => `<col min="${i + 1}" max="${i + 1}" width="${w}" customWidth="1"/>`).join('')}</cols>
<sheetData>${rows}</sheetData>${(sh.merges || []).length ? `<mergeCells count="${sh.merges.length}">${sh.merges.map(m => `<mergeCell ref="${m}"/>`).join('')}</mergeCells>` : ''}
<pageSetup paperSize="9" fitToWidth="1" fitToHeight="0" orientation="${sh.land ? 'landscape' : 'portrait'}"/></worksheet>`;
  }
  function book(sheets){
    const files = [
      ['[Content_Types].xml', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>${sheets.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>`).join('')}</Types>`],
      ['_rels/.rels', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>`],
      ['xl/workbook.xml', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>${sheets.map((s, i) => `<sheet name="${esc(s.name)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('')}</sheets></workbook>`],
      ['xl/_rels/workbook.xml.rels', `<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">${sheets.map((_, i) => `<Relationship Id="rId${i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')}<Relationship Id="rId${sheets.length + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>`],
      ['xl/styles.xml', styles], ...sheets.map((s, i) => [`xl/worksheets/sheet${i + 1}.xml`, sheetXml(s)])];
    return zip(files);
  }

  // ── 장부 내용 ──
  const md = t => { const d = new Date(t.replace(' ', 'T') + ':00+08:00'); return `${d.getMonth() + 1}월${d.getDate()}일` };
  const memo = r => String(r || '').replace(/\s*·?\s*엑셀 장부 이관$/, '').replace(/^회비 납부 현황에서 자동 등록.*$/, '').trim();
  const ROLE = ['회장','부회장','총무','감독','코치'];
  const round = x => Math.round(x * 100) / 100;

  function duesSheet(L, R){
    const yy = String(L.year).slice(2), fee = +L.fee || 0, D = {};
    L.dues.forEach(d => { (D[d.mid] = D[d.mid] || {})[d.ym] = d });
    const mem = L.members.slice().sort((a, b) => {
      const g = m => m.left_at ? 2 : ROLE.includes(m.role) ? 0 : 1, ga = g(a), gb = g(b);
      return ga - gb || (ga == 0 ? ROLE.indexOf(a.role) - ROLE.indexOf(b.role) : 0) || a.id - b.id });
    const rows = [[null, { v: '▣ 무석 한인 축구회', s: S.title }], [null, { v: `회비 ： ${fee || '-'}RMB/월`, s: S.sec }],
      [null, ...['NO','회원 성명','연령','임원진','연락처','Back No.','SIZE', ...Array.from({ length: 12 }, (_, i) => `${i + 1}월`), `${yy}年 미납금`, '년누계', '비고'].map(v => ({ v, s: S.h }))]];
    const now = new Date(Date.now() + 8 * 3600e3), cym = now.toISOString().slice(0, 7);
    mem.forEach((m, i) => {
      const left = !!m.left_at, staff = ROLE.includes(m.role), d = D[m.id] || {}, yr = d[String(L.year)];
      const cells = []; let tot = 0, unpaid = 0; let note = '';
      if(yr && yr.status == '연납'){ const a = +yr.amount || 0, k = fee ? Math.min(12, Math.round(a / fee)) : 12; tot = a;
        for(let j = 0; j < 12; j++) cells.push(j < k ? (fee || '') : '-'); note = `${yy}년 완납`; if(fee && a < fee * 10) note += ' (감면)' }
      else for(let j = 1; j <= 12; j++){
        const x = d[`${L.year}-${String(j).padStart(2, '0')}`];
        if(!x) cells.push('-');
        else if(x.status == '납부'){ cells.push(+x.amount || 0); tot += +x.amount || 0 }
        else if(x.status == '면제') cells.push('면제');
        else if(x.status == '일시중단') cells.push('중단');
        else if(x.status == '미납'){ cells.push(''); if(`${L.year}-${String(j).padStart(2, '0')}` <= cym){ unpaid++ } }
        else cells.push('-');
      }
      if(!note && Object.values(d).some(x => x.status == '면제')) note = '면제';
      if(left) note = (note ? note + ' · ' : '') + '탈퇴';
      if(m.joined_on && String(m.joined_on).startsWith(String(L.year))) note = (note ? note + ' · ' : '') + `${+String(m.joined_on).slice(5, 7)}월 신입`;
      const age = m.birth ? now.getUTCFullYear() - +String(m.birth).slice(0, 4) : '';
      const cs = left ? S.left : S.c, ns = left ? S.numLeft : S.num;
      rows.push([null, { v: i + 1, s: cs }, { v: m.name, s: left ? S.left : staff ? S.staff : S.mem }, { v: age, s: cs }, { v: staff ? m.role : '', s: cs }, { v: '', s: cs },
        { v: m.back_no || '', s: cs }, { v: m.size || '', s: cs }, ...cells.map(v => ({ v, s: typeof v == 'number' ? ns : cs })),
        { v: unpaid * fee, s: ns }, { v: round(tot), s: ns }, { v: note, s: left ? S.left : S.b }]);
    });
    const first = 4, last = rows.length;
    rows.push([null, { v: '소계', s: S.sub }, ...Array(6).fill({ v: '', s: S.sub }),
      ...Array.from({ length: 14 }, (_, j) => ({ f: `SUM(${col(8 + j)}${first}:${col(8 + j)}${last})`, s: S.tot })), { v: '', s: S.sub }]);
    rows.push([null, { v: '합계', s: S.sub }, ...Array(19).fill({ v: '', s: S.sub }), { f: `${col(21)}${last + 1}`, s: S.tot }, { v: '', s: S.sub }, { v: '', s: S.sub }]);
    return { name: `${yy}년회비`, cols: [2, 5, 10, 5, 7, 8, 7, 6, ...Array(12).fill(6.5), 9, 9, 22], rows, land: true,
      merges: [`B${last + 1}:H${last + 1}`, `B${last + 2}:T${last + 2}`] };
  }

  // 월별 지출입: 보내 준 '지출입내역서'와 같은 칸 배치 (회비 8~19행 · 구장 22~31행 · 상세 34~43행 · 46행 결산 수식)
  // 칸이 모자라면 그 구역만 늘어나고 아래 위치·수식이 함께 밀림
  // 구장 사용권: 그 달 말일 기준 남은 횟수 (예: '요동구장 25회 · 체육공원 3회')
  function vcAt(L, yy, m){
    const y = String(yy).length == 2 ? 2000 + +yy : +yy, end = `${y}-${String(m).padStart(2, '0')}-${String(new Date(y, m, 0).getDate()).padStart(2, '0')}`;
    return (L.vc || []).map(v => { const b = v.packs.filter(k => k.st == 'ok' && String(k.at) <= end).reduce((a, k) => a + k.cnt, 0), u = (v.uses || []).filter(d => String(d) <= end).length;
      return b || u ? `${v.name} ${b - u}회` : '' }).filter(Boolean).join(' · ');
  }
  function monthSheets(L){
    const yy = String(L.year).slice(2); let bal = +L.carry || 0; const out = [];
    const B = { s: S.b }, blank = n => Array.from({ length: n }, () => ({ v: '', s: S.b }));
    for(let m = 1; m <= 12; m++){
      const P = L.pays.filter(p => +p.t.slice(5, 7) == m);
      const duesP = P.filter(p => p.type == '수입' && p.category == '회비');
      const field = P.filter(p => p.type == '지출' && (p.category == '구장' || p.category == '음료'));
      const det = P.filter(p => !duesP.includes(p) && !field.includes(p));
      // 같은 날·같은 달분 회비는 엑셀처럼 한 줄로 묶기 (예: 김재원,이상민,김군 600)
      const G = [], gk = {};
      duesP.forEach(p => { const mm = (p.title.match(/\(([\d~\-,]+)월분\)/) || p.title.match(/(\d{1,2})월 회비/) || [])[1] || (/연회비|연납/.test(p.title) ? '1~12' : '');
        const note = memo(p.reason), k = p.t.slice(0, 10) + '|' + mm + '|' + note.replace(/\d+명 함께 [\d.,]+원/, '');
        if(!gk[k]){ gk[k] = { names: [], amt: 0, mm, t: p.t, note: note.replace(/\s*·?\s*\d+명 함께 [\d.,]+원/, '') }; G.push(gk[k]) }
        gk[k].names.push(p.who || p.title.replace(/^.*· /, '').replace(/ \(.*$/, '')); gk[k].amt += +p.amount });
      const inc = round(P.filter(p => p.type == '수입').reduce((a, p) => a + +p.amount, 0)), sp = round(P.filter(p => p.type == '지출').reduce((a, p) => a + +p.amount, 0));
      const carry = round(bal); bal = round(bal + inc - sp);
      const n1 = Math.max(12, G.length), n2 = Math.max(10, field.length), n3 = Math.max(10, det.length);
      const r1 = 8, r2 = r1 + n1 + 2, r3 = r2 + n2 + 2, rT = r3 + n3, rS = rT + 2;   // 첫 데이터 행 · 총계 행
      const rows = [], merges = ['B2:F4', 'G3:G5', 'H3:H5', 'I3:I5'], set = (r, arr) => { rows[r - 1] = arr };
      set(2, [null, { v: `${L.year}년 ${String(m).padStart(2, '0')}월 지출입 내역`, s: S.title }, null, null, null, null, { v: '총무', s: S.h }, { v: '운영진', s: S.h }, { v: '감사', s: S.h }]);
      set(3, [null, null, null, null, null, null, { v: '', s: S.c }, { v: '확인', s: S.c }, { v: '확인', s: S.c }]);
      set(4, [null, null, null, null, null, null, { v: '', s: S.c }, { v: '', s: S.c }, { v: '', s: S.c }]);
      set(5, [null, null, { v: '전월 이관', s: S.bb }, { v: carry, s: S.numB }, { v: '잔액', s: S.bb }, { f: `D5+F${rS}`, v: bal, s: S.numB }, { v: '', s: S.c }, { v: '', s: S.c }, { v: '', s: S.c }]);
      // 회비
      set(r1 - 2, [null, { v: '회비', s: S.sec }, ...blank(7)]); merges.push(`B${r1 - 2}:I${r1 - 2}`);
      set(r1 - 1, [null, ...['No','회원 명','수입','월','납입 날짜','비고','',''].map(v => ({ v, s: S.h }))]); merges.push(`G${r1 - 1}:I${r1 - 1}`);
      for(let i = 0; i < n1; i++){ const g = G[i], r = r1 + i;
        set(r, [null, { v: i + 1, s: S.c }, { v: g ? g.names.join(',') : '', s: S.b }, { v: g ? round(g.amt) : '', s: S.num }, { v: g ? (/^\d+$/.test(g.mm) ? +g.mm : g.mm) : '', s: S.c },
          { v: g ? md(g.t) : '', s: S.c }, { v: g ? g.note : '', s: S.txtL }, { v: '', s: S.b }, { v: '', s: S.b }]); merges.push(`G${r}:I${r}`) }
      // 구장 및 물
      set(r2 - 2, [null, { v: '구장 및 물', s: S.sec }, ...blank(7)]); merges.push(`B${r2 - 2}:I${r2 - 2}`);
      set(r2 - 1, [null, ...['No','구장 명','지출','날짜','비고','','',''].map(v => ({ v, s: S.h }))]); merges.push(`F${r2 - 1}:I${r2 - 1}`);
      for(let i = 0; i < n2; i++){ const p = field[i], r = r2 + i;
        set(r, [null, { v: i + 1, s: S.c }, { v: p ? p.title : '', s: S.b }, { v: p ? +p.amount : '', s: S.num }, { v: p ? md(p.t) : '', s: S.c }, { v: p ? memo(p.reason) : '', s: S.txtL }, { v: '', s: S.b }, { v: '', s: S.b }, { v: '', s: S.b }]); merges.push(`F${r}:I${r}`) }
      // 상세내역
      set(r3 - 2, [null, { v: '', s: S.sec }, ...blank(7)]); merges.push(`B${r3 - 2}:I${r3 - 2}`);
      set(r3 - 1, [null, ...['No','상세내역','수입','지출','날짜','비고','',''].map(v => ({ v, s: S.h }))]); merges.push(`G${r3 - 1}:I${r3 - 1}`);
      for(let i = 0; i < n3; i++){ const p = det[i], r = r3 + i;
        set(r, [null, { v: i + 1, s: S.c }, { v: p ? p.title + (p.who && !p.title.includes(p.who) ? ` (${p.who})` : '') : '', s: S.b }, { v: p && p.type == '수입' ? +p.amount : '', s: S.num },
          { v: p && p.type == '지출' ? +p.amount : '', s: S.num }, { v: p ? md(p.t) : '', s: S.c }, { v: p ? memo(p.reason) : '', s: S.txtL }, { v: '', s: S.b }, { v: '', s: S.b }]); merges.push(`G${r}:I${r}`) }
      // 당월 총계 · 결산 (수식은 엑셀처럼, 값도 함께 넣어 바로 보이게)
      set(rT, [null, { v: '당월 총계', s: S.sec }, ...blank(7)]); merges.push(`B${rT}:I${rT}`);
      set(rT + 1, [null, { v: '결산', s: S.h }, { v: '', s: S.h }, { v: '당월 수입', s: S.h }, { v: '당월 지출', s: S.h }, { v: '총계', s: S.h }, { v: '구장 사용카드 잔여 횟수 현황', s: S.h }, { v: '', s: S.h }, { v: '', s: S.h }]);
      set(rS, [null, { v: '', s: S.h }, { v: '', s: S.h }, { f: `SUM(D${r1}:D${r1 + n1 - 1})+SUM(D${r3}:D${r3 + n3 - 1})`, v: inc, s: S.tot }, { f: `SUM(D${r2}:D${r2 + n2 - 1},E${r3}:E${r3 + n3 - 1})`, v: sp, s: S.tot },
        { f: `D${rS}-E${rS}`, v: round(inc - sp), s: S.tot }, { v: vcAt(L, yy, m), s: S.txtL }, { v: '', s: S.b }, { v: '', s: S.b }]);
      merges.push(`B${rT + 1}:C${rS}`, `G${rT + 1}:I${rT + 1}`, `G${rS}:I${rS}`);
      out.push({ name: `${yy}년${String(m).padStart(2, '0')}월_지출입`, cols: [2.3, 4.9, 29.2, 9.7, 10.7, 12.4, 10.4, 9, 9], rows: Array.from(rows, x => x || null), merges });
    }
    return out;
  }

  function summarySheet(L, R){
    const rows = [null, [null, { v: `${L.year}년 연간 결산`, s: S.title }], null];
    const h = (...a) => rows.push([null, ...a.map(v => ({ v, s: S.h }))]);
    const t = v => rows.push(null, [null, { v, s: S.sec }]);
    const end = round((+R.carry || 0) + (+R.income || 0) - (+R.spend || 0));
    t('총결산'); h('구분', '금액');
    [['전기 이월', R.carry], ['연간 수입', R.income], ['연간 지출', R.spend], ['연말 잔액', end]].forEach(([k, v], i) => rows.push([null, { v: k, s: i == 3 ? S.bb : S.b }, { v: round(+v), s: i == 3 ? S.tot : S.num }]));
    t('수입 구성'); h('항목', '건수', '금액');
    (R.icats || []).forEach(c => rows.push([null, { v: c.cat, s: S.b }, { v: +c.cnt, s: S.c }, { v: +c.amt, s: S.num }]));
    t('항목별 지출'); h('항목', '금액');
    (R.cats || []).forEach(c => rows.push([null, { v: c.cat, s: S.b }, { v: +c.amt, s: S.num }]));
    t('월별 수입·지출'); h('월', '수입', '지출', '차액');
    (R.months || []).forEach(m => rows.push([null, { v: `${m.m}월`, s: S.c }, { v: +m.in, s: S.num }, { v: +m.out, s: S.num }, { v: round(m.in - m.out), s: S.num }]));
    const dn = R.donors || [];
    t(`찬조 내역 (${dn.length}명 · 합계 ${dn.reduce((a, x) => a + +x.total, 0).toLocaleString()})`); h('이름', '내역', '금액');
    dn.forEach(x => rows.push([null, { v: x.who, s: S.bb }, { v: x.items.map(i => `${i.title.replace(' · ' + x.who, '')} ${(+i.amount).toLocaleString()}`).join(', '), s: S.txtL }, { v: +x.total, s: S.num }]));
    const ro = R.roster || {}, du = R.duesum || {}, nm = l => (l || []).map(x => typeof x == 'string' ? x : x.name).join(', ') || '없음';
    t('회원 현황'); h('구분', '인원', '명단');
    rows.push([null, { v: '현재 회원', s: S.b }, { v: ro.active || 0, s: S.c }, { v: (ro.staff || []).map(x => `${x.role} ${x.name}`).join(', '), s: S.txtL }]);
    rows.push([null, { v: '신입', s: S.b }, { v: (ro.joined || []).length, s: S.c }, { v: (ro.joined || []).map(x => `${x.name}(${+String(x.on).slice(5, 7)}월)`).join(', ') || '없음', s: S.txtL }]);
    rows.push([null, { v: '탈퇴', s: S.b }, { v: (ro.left || []).length, s: S.c }, { v: nm(ro.left), s: S.txtL }]);
    t('회비 현황'); h('구분', '인원', '명단');
    [['연납 (완납)', du.yearly], ['월납', du.monthly], ['면제', du.exempt]].forEach(([k, l]) => rows.push([null, { v: k, s: S.b }, { v: (l || []).length, s: S.c }, { v: nm(l), s: S.txtL }]));
    rows.push([null, { v: '회비 수입', s: S.bb }, { v: '', s: S.b }, { v: ((R.icats || []).find(c => c.cat == '회비') || {}).amt || 0, s: S.tot }]);
    return { name: '연간결산', cols: [2, 16, 14, 45, 12], rows };
  }

  window.ledgerXlsx = (L, R) => {
    const M = monthSheets(L), now = new Date(Date.now() + 8 * 3600e3), last = L.year < now.getUTCFullYear() ? 12 : now.getUTCMonth() + 1;
    const order = [M[last - 1], duesSheet(L, R), ...M.slice(0, last - 1).reverse()];   // 엑셀처럼: 이번 달 → 회비 → 지난달들
    return book([...order, summarySheet(L, R)]) };
  window.ledgerMonthXlsx = (L, m) => book([monthSheets(L)[m - 1]]);
})();
