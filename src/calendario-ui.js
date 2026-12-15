// ============================================================
//  CALENDARIO ACADÉMICO
// ============================================================
// La app sabía qué materias llevas y dónde caen en una semana, pero no en qué
// punto del semestre estás. Esto le pone fecha: en qué periodo vas, cuánto
// falta para que terminen clases y para la próxima reinscripción, y qué días
// no hay clase.
//
// Los datos salen de api/calendario.php (tablas periodo y evento_calendario).

const CAL_MESES = ["ene", "feb", "mar", "abr", "may", "jun",
                   "jul", "ago", "sep", "oct", "nov", "dic"];

// "2026-12-18" -> Date local. new Date("2026-12-18") lo interpreta como UTC y
// en México se recorre un día; por eso se parte a mano.
function calFecha(iso) {
  const p = String(iso).split("-");
  return new Date(+p[0], +p[1] - 1, +p[2]);
}
function calHoy() {
  const d = new Date();
  return new Date(d.getFullYear(), d.getMonth(), d.getDate());
}
function calDias(a, b) { return Math.round((b - a) / 86400000); }
function calCorta(d) { return d.getDate() + " " + CAL_MESES[d.getMonth()]; }
function calDiasTxt(n) { return n === 1 ? "1 día" : n + " días"; }

const CAL_HAY = typeof CALENDARIO !== "undefined";

// Días en los que no hay clase
const CAL_INHABIL = {
  vacaciones: "vacaciones",
  descanso: "día de descanso obligatorio",
  sindical: "día de descanso por acuerdo sindical",
  politecnico: "Día del Politécnico",
  planeacion: "planeación académica",
};

// Eventos que cubren una fecha
function calEventosDe(d) {
  if (!CAL_HAY) return [];
  return CALENDARIO.eventos.filter((e) => d >= calFecha(e.ini) && d <= calFecha(e.fin));
}

// Si no hay clase ese día, devuelve el motivo; si sí hay, null.
// Un día puede caer en dos cosas a la vez (el 25 de diciembre es vacaciones Y
// descanso obligatorio): gana el motivo más específico.
const CAL_PRIORIDAD = ["politecnico", "descanso", "sindical", "planeacion", "vacaciones"];
function calInhabil(d) {
  const tipos = calEventosDe(d).map((x) => x.tipo).filter((t) => CAL_INHABIL[t]);
  if (!tipos.length) return null;
  const t = CAL_PRIORIDAD.find((p) => tipos.includes(p)) || tipos[0];
  return CAL_INHABIL[t];
}

// Periodo escolar que contiene la fecha (null si estás entre periodos)
function calPeriodoDe(d) {
  if (!CAL_HAY) return null;
  return CALENDARIO.periodos.find((p) => {
    if (!p.fin) return false;
    return d >= calFecha(p.inicio) && d <= calFecha(p.fin);
  }) || null;
}

// Siguiente periodo que todavía no empieza
function calProximoPeriodo(d) {
  if (!CAL_HAY) return null;
  return CALENDARIO.periodos.find((p) => calFecha(p.inicio) > d) || null;
}

// Semana N de M dentro del periodo
function calSemana(p, d) {
  const ini = calFecha(p.inicio), fin = calFecha(p.fin);
  const total = Math.ceil((calDias(ini, fin) + 1) / 7);
  const n = Math.floor(calDias(ini, d) / 7) + 1;
  return { n: Math.min(n, total), total };
}

// Lo que sigue: fin de clases, reinscripción o inicio, lo que caiga más cerca
function calProximoHito(d) {
  if (!CAL_HAY) return null;
  const hitos = [];
  CALENDARIO.periodos.forEach((p) => {
    if (p.fin) hitos.push({ fecha: calFecha(p.fin), txt: "Terminan clases de " + p.id });
    if (p.reinsIni) hitos.push({ fecha: calFecha(p.reinsIni), txt: "Reinscripción de " + p.id });
    hitos.push({ fecha: calFecha(p.inicio), txt: "Empieza " + p.id });
  });
  return hitos.filter((h) => h.fecha >= d).sort((a, b) => a.fecha - b.fecha)[0] || null;
}

// Lunes a viernes de la semana en curso (si es fin de semana, la que entra)
function calSemanaActual() {
  const hoy = calHoy();
  const dow = hoy.getDay();                       // 0 dom … 6 sáb
  const offset = dow === 0 ? 1 : dow === 6 ? 2 : 1 - dow;
  const lunes = new Date(hoy.getFullYear(), hoy.getMonth(), hoy.getDate() + offset);
  return DIAS.map((dia, i) => {
    const f = new Date(lunes.getFullYear(), lunes.getMonth(), lunes.getDate() + i);
    return { dia, fecha: f, inhabil: calInhabil(f), hoy: f.getTime() === hoy.getTime() };
  });
}

function renderCalFranja() {
  const el = document.getElementById("calFranja");
  if (!el) return;
  if (!CAL_HAY) { el.hidden = true; return; }

  const hoy = calHoy();
  const p = calPeriodoDe(hoy);
  const partes = [];

  if (p) {
    const s = calSemana(p, hoy);
    partes.push(`<span class="cf-periodo">${esc(p.id)}</span>
                 <span class="cf-sem">semana ${s.n} de ${s.total}</span>`);
  } else {
    const sig = calProximoPeriodo(hoy);
    partes.push(`<span class="cf-periodo">Entre periodos</span>` +
      (sig ? `<span class="cf-sem">el que entra es ${esc(sig.id)}</span>` : ""));
  }

  const motivo = calInhabil(hoy);
  if (motivo) partes.push(`<span class="cf-hoy">Hoy no hay clase · ${esc(motivo)}</span>`);

  const hito = calProximoHito(hoy);
  if (hito) {
    const n = calDias(hoy, hito.fecha);
    const cuando = n === 0 ? "hoy" : "en " + calDiasTxt(n);
    partes.push(`<span class="cf-hito">${esc(hito.txt)} <b>${cuando}</b>
                 <span class="cf-fecha">${calCorta(hito.fecha)}</span></span>`);
  }

  el.innerHTML = partes.join("");
  el.hidden = false;
}

renderCalFranja();

// ============================================================
//  PESTAÑA · CALENDARIO
// ============================================================
const CAL_TIPOS = {
  reinscripcion:   { lbl: "Inscripción y reinscripción", cls: "t-reins" },
  inicio:          { lbl: "Inicio del periodo escolar", cls: "t-inicio" },
  fin:             { lbl: "Fin del periodo escolar", cls: "t-fin" },
  ordinaria:       { lbl: "Registro de evaluación ordinaria", cls: "t-ord" },
  extraordinaria:  { lbl: "Registro de evaluación extraordinaria", cls: "t-ext" },
  inscripcion_ets: { lbl: "Inscripción a ETS", cls: "t-inscets" },
  ets:             { lbl: "Evaluación a título de suficiencia", cls: "t-ets" },
  limite_saberes:  { lbl: "Límite de evaluación por saberes previos", cls: "t-saberes" },
  politecnico:     { lbl: "Día del Politécnico", cls: "t-ipn" },
  descanso:        { lbl: "Día de descanso obligatorio", cls: "t-descanso" },
  sindical:        { lbl: "Descanso por acuerdo sindical", cls: "t-sindical" },
  vacaciones:      { lbl: "Vacaciones", cls: "t-vacas" },
  planeacion:      { lbl: "Planeación académica", cls: "t-plan" },
};
// Cuál gana el relleno cuando se enciman
const CAL_ORDEN = ["fin", "inicio", "reinscripcion", "ets", "inscripcion_ets", "extraordinaria",
                   "ordinaria", "politecnico", "limite_saberes", "descanso", "sindical",
                   "vacaciones", "planeacion"];

const calEstado = { vista: "proximos", tipoFiltro: "" };

function calRangoTxt(iniIso, finIso) {
  const a = calFecha(iniIso), b = calFecha(finIso);
  if (iniIso === finIso) return calCorta(a);
  if (a.getFullYear() === b.getFullYear() && a.getMonth() === b.getMonth()) {
    return `${a.getDate()}–${b.getDate()} ${CAL_MESES[a.getMonth()]}`;
  }
  return `${calCorta(a)} – ${calCorta(b)}`;
}

function renderCalProximos(hoy) {
  const box = document.getElementById("calProximos");
  if (!box || !CAL_HAY) return;

  const prox = CALENDARIO.eventos
    .filter((e) => CAL_TIPOS[e.tipo] && calFecha(e.fin) >= hoy)
    .sort((a, b) => a.ini.localeCompare(b.ini) || a.fin.localeCompare(b.fin))
    .slice(0, 6);

  if (!prox.length) { box.innerHTML = ""; return; }

  box.innerHTML = `
    <div class="ag-cab">
      <h3 class="pd-section">Próximas fechas oficiales del IPN</h3>
      ${calEstado.tipoFiltro ? `<button type="button" class="cal-reset" data-cal-tipo="">Mostrar todo</button>` : ""}
    </div>
    <ul class="cal-prox-lista">
      ${prox.map((e) => {
        const info = CAL_TIPOS[e.tipo];
        const ini = calFecha(e.ini), fin = calFecha(e.fin);
        const enCurso = hoy >= ini && hoy <= fin;
        const faltan = calDias(hoy, ini);
        const badge = enCurso ? "En curso" : (faltan === 0 ? "Hoy" : `En ${calDiasTxt(faltan)}`);
        const active = calEstado.tipoFiltro === e.tipo ? " on" : "";
        return `
          <li>
            <button type="button" class="cal-prox-item${active}" data-cal-tipo="${esc(e.tipo)}" title="Clic para resaltar estos días en el calendario">
              <span class="cd ${info.cls}"></span>
              <span class="cal-prox-fecha">${esc(calRangoTxt(e.ini, e.fin))}</span>
              <span class="cal-prox-lbl">${esc(info.lbl)}</span>
              ${e.periodo ? `<span class="cal-prox-per">${esc(e.periodo)}</span>` : ""}
              <span class="cal-prox-cuando${enCurso || faltan === 0 ? " ya" : ""}">${esc(badge)}</span>
            </button>
          </li>`;
      }).join("")}
    </ul>`;
}

function calMesHtml(anio, mes, hoy) {
  const primero = new Date(anio, mes, 1);
  const dias = new Date(anio, mes + 1, 0).getDate();
  const esActual = anio === hoy.getFullYear() && mes === hoy.getMonth();
  const esPasado = anio < hoy.getFullYear() || (anio === hoy.getFullYear() && mes < hoy.getMonth());
  const filtro = calEstado.tipoFiltro;

  let celdas = "";
  for (let i = 0; i < primero.getDay(); i++) celdas += `<span class="cd vacia"></span>`;
  for (let d = 1; d <= dias; d++) {
    const f = new Date(anio, mes, d);
    const iso = `${anio}-${String(mes + 1).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
    const tipos = calEventosDe(f).map((e) => e.tipo).filter((t) => CAL_TIPOS[t]);
    const gana = CAL_ORDEN.find((t) => tipos.includes(t));
    // Recordatorios del usuario (agenda.js): un puntito, gris si ya pasó.
    const recs = typeof recordatoriosDel === "function" ? recordatoriosDel(iso) : [];
    const coincideFiltro = filtro ? tipos.includes(filtro) : true;
    const cls = [
      "cd",
      gana ? CAL_TIPOS[gana].cls : "",
      f.getTime() === hoy.getTime() ? "cd-hoy" : "",
      recs.length ? (f < hoy ? "cd-rec pasado" : "cd-rec") : "",
      filtro ? (coincideFiltro ? "cd-hit" : "cd-dim") : "",
    ].filter(Boolean).join(" ");
    const lineas = tipos.map((t) => CAL_TIPOS[t].lbl)
      .concat(recs.map((r) => "📌 " + (r.hora ? r.hora + " " : "") + r.titulo));
    const titulo = lineas.length ? ` title="${esc(lineas.join(" · "))}"` : "";
    // data-fecha: al tocar el día se abre la agenda (agenda.js)
    celdas += `<span class="${cls}" data-fecha="${iso}"${titulo}>${d}</span>`;
  }
  return `<div class="cal-mes${esActual ? " actual" : ""}${esPasado ? " pasado" : ""}">
      <div class="cal-mes-tit">${CAL_MESES[mes]} <span>${anio}</span>${esActual ? ` <small class="cal-mes-hoy">Hoy</small>` : ""}</div>
      <div class="cal-dow">${["D", "L", "M", "M", "J", "V", "S"].map((x) => `<span>${x}</span>`).join("")}</div>
      <div class="cal-dias">${celdas}</div>
    </div>`;
}

function rangoMesesParaVista(hoy, desdeMin, hastaMax) {
  if (calEstado.vista === "proximos") {
    const inicioMesActual = new Date(hoy.getFullYear(), hoy.getMonth(), 1);
    if (inicioMesActual <= hastaMax) {
      return { desde: inicioMesActual > desdeMin ? inicioMesActual : desdeMin, hasta: hastaMax };
    }
  }
  const per = CALENDARIO.periodos.find((p) => p.id === calEstado.vista);
  if (per) {
    const ini = calFecha(per.reinsIni || per.inicio);
    const fin = per.fin ? calFecha(per.fin) : calFecha(per.inicio);
    return { desde: ini, hasta: fin };
  }
  return { desde: desdeMin, hasta: hastaMax };
}

function renderCalendario() {
  const sub = document.getElementById("calSub");
  const wPer = document.getElementById("calPeriodos");
  const wTools = document.getElementById("calTools");
  const wMes = document.getElementById("calMeses");
  const wLey = document.getElementById("calLeyenda");
  if (!wMes) return;
  if (!CAL_HAY) {
    if (sub) sub.textContent = "No hay calendario cargado.";
    return;
  }

  const hoy = calHoy();
  const actual = calPeriodoDe(hoy);
  if (sub) {
    sub.innerHTML = `Calendario oficial del IPN (modalidad escolarizada). Toca cualquier día para ver sus eventos o agregar un recordatorio.`;
  }

  renderCalProximos(hoy);

  wPer.innerHTML = CALENDARIO.periodos.map((p) => {
    const esActual = actual && actual.id === p.id;
    const pasado = p.fin && calFecha(p.fin) < hoy;
    const fila = (k, v) => `<div class="cp-row"><span>${k}</span><b>${v}</b></div>`;
    const rango = (a, b) => a ? (b && b !== a ? calCorta(calFecha(a)) + " – " + calCorta(calFecha(b)) : calCorta(calFecha(a))) : "—";
    let progHTML = "";
    if (esActual) {
      const s = calSemana(p, hoy);
      const pct = Math.max(4, Math.min(100, Math.round((s.n / s.total) * 100)));
      const rest = Math.max(0, calDias(hoy, calFecha(p.fin)));
      progHTML = `${fila("Semana", `${s.n} de ${s.total} · quedan ${calDiasTxt(rest)}`)}
        <div class="cp-bar" aria-hidden="true"><span style="width:${pct}%"></span></div>`;
    }
    return `<article class="cal-periodo${esActual ? " actual" : ""}${pasado ? " pasado" : ""}">
        <header>${esc(p.id)}${esActual ? `<span class="cp-chip">en curso</span>` : pasado ? `<span class="cp-chip past">concluido</span>` : ""}</header>
        ${fila("Reinscripción", rango(p.reinsIni, p.reinsFin))}
        ${fila("Clases", rango(p.inicio, "") + (p.fin ? " – " + calCorta(calFecha(p.fin)) : " – ?"))}
        ${progHTML}
      </article>`;
  }).join("");

  const todas = CALENDARIO.eventos.flatMap((e) => [calFecha(e.ini), calFecha(e.fin)]);
  const desdeMin = new Date(Math.min(...todas)), hastaMax = new Date(Math.max(...todas));
  const { desde, hasta } = rangoMesesParaVista(hoy, desdeMin, hastaMax);

  let html = "", nMeses = 0, a = desde.getFullYear(), m = desde.getMonth();
  while (a < hasta.getFullYear() || (a === hasta.getFullYear() && m <= hasta.getMonth())) {
    html += calMesHtml(a, m, hoy);
    nMeses++;
    m++; if (m > 11) { m = 0; a++; }
  }
  wMes.innerHTML = html;

  if (wTools) {
    const botones = [
      ["proximos", "Desde este mes"],
      ["todos", "Todo el ciclo"],
      ...CALENDARIO.periodos.map((p) => [p.id, `Periodo ${p.id}`]),
    ];
    wTools.innerHTML = `
      <div class="cal-vistas" role="group" aria-label="Meses a mostrar">
        ${botones.map(([id, lbl]) => `<button type="button" class="opt-fbtn${calEstado.vista === id ? " on" : ""}" data-cal-vista="${esc(id)}">${esc(lbl)}</button>`).join("")}
      </div>
      <span class="cal-tools-info">${nMeses} mes${nMeses === 1 ? "" : "es"}${calEstado.tipoFiltro ? ` · filtrando: <b>${esc(CAL_TIPOS[calEstado.tipoFiltro]?.lbl || "")}</b> <button type="button" class="cal-reset" data-cal-tipo="">✕</button>` : ""}</span>`;
  }

  // Leyenda interactiva: clic en un tipo para resaltarlo en todos los meses
  const usados = new Set(CALENDARIO.eventos.map((e) => e.tipo));
  wLey.innerHTML = CAL_ORDEN.filter((t) => usados.has(t)).map((t) => {
    const on = calEstado.tipoFiltro === t ? " on" : "";
    return `<button type="button" class="cl-item${on}" data-cal-tipo="${esc(t)}" title="Clic para resaltar días de ${esc(CAL_TIPOS[t].lbl)}">
      <span class="cd ${CAL_TIPOS[t].cls}"></span>${esc(CAL_TIPOS[t].lbl)}
    </button>`;
  }).join("");
}

// Delegación para filtros de vista y leyenda interactiva en #pane-calendario
document.getElementById("pane-calendario")?.addEventListener("click", (e) => {
  const vb = e.target.closest("[data-cal-vista]");
  if (vb) {
    calEstado.vista = vb.dataset.calVista;
    renderCalendario();
    return;
  }
  const tb = e.target.closest("[data-cal-tipo]");
  if (tb) {
    const t = tb.dataset.calTipo;
    calEstado.tipoFiltro = (!t || calEstado.tipoFiltro === t) ? "" : t;
    renderCalendario();
  }
});
