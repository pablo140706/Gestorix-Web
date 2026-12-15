// ============================================================
//  PESTAÑA 4 · OPTATIVAS — Rutas de especialización y oferta viva
// ============================================================
const rutasOptEl = document.getElementById("rutasOpt");
const optState = { q: "", filtro: "todas", abiertas: new Set() };

const normRama = (s) => String(s || "").toLowerCase()
  .normalize("NFD").replace(/\p{Diacritic}/gu, "")
  .replace(/[^a-z0-9 ]/g, " ").replace(/\s+/g, " ").trim();

// Índice rápido de ofertas del periodo actual por clave de materia
function ofertasPorClave() {
  const map = new Map();
  schedActual().forEach((e) => {
    if (!e.clave) return;
    if (!map.has(e.clave)) map.set(e.clave, []);
    map.get(e.clave).push(e);
  });
  return map;
}

// Nombre canónico para guardar en state.subjects[slotId].name
function nombreParaSlot(slotLabel, titulo) {
  return `Optativa ${slotLabel} · ${titleCase(titulo)}`;
}

// Estado normalizado de todos los lugares de optativa de la carrera activa
function leerSlotsOptativas() {
  const ramaPorClave = new Map();
  if (CARRERA === "ISC" && typeof ESPECIALIZACIONES !== "undefined") {
    ESPECIALIZACIONES.forEach((esp) => esp.materias.forEach((m) => ramaPorClave.set(m.clave, esp.nombre)));
  } else {
    PLAN_ACTIVO.optativas.forEach((o) => ramaPorClave.set(o.clave, o.nom));
  }

  return Object.entries(OPT_SLOTS).map(([id, info]) => {
    const raw = state.subjects[id] || {};
    const rec = getSub(id, info.defName);
    const clave = raw.clave || "";
    const m = (rec.name || "").match(/·\s*(.+)$/);
    const rama = (clave && ramaPorClave.get(clave)) || (m ? m[1].trim() : null);
    const inHorario = state.horario.some((h) => h.sid === id);
    return {
      id,
      label: info.label,
      sem: info.sem,
      defName: info.defName,
      clave,
      rama,
      status: rec.status,
      soloEts: !!rec.soloEts,
      inHorario,
    };
  });
}

function resumenOfertaPill(list) {
  if (!list.length) return `<span class="opt-of vacia" title="No hay grupos publicados en SAES este periodo">Sin oferta</span>`;
  let mat = 0, vesp = 0;
  list.forEach((e) => { if (turnoDeGrupo(e.grupo) === "V") vesp++; else mat++; });
  const turnos = [mat ? `☀️${mat}` : "", vesp ? `🌙${vesp}` : ""].filter(Boolean).join(" ");
  return `<span class="opt-of ok" title="${list.length} grupo(s) abierto(s) este periodo">${list.length} grp${list.length === 1 ? "" : "s"} · ${turnos}</span>`;
}

function estadoPasoBadge(slotMatch) {
  if (!slotMatch) return "";
  if (slotMatch.status === "aprobada") return `<span class="opt-st apro">✓ Aprobada (${esc(slotMatch.label)})</span>`;
  if (slotMatch.inHorario) return `<span class="opt-st hor">🗓️ En horario (${esc(slotMatch.label)})</span>`;
  if (slotMatch.status === "reprobada") return `<span class="opt-st repr">⚠ Reprobada (${esc(slotMatch.label)})</span>`;
  return `<span class="opt-st eleg">✓ Elegida en ${esc(slotMatch.label)}</span>`;
}

function accionesDePaso({ sem, clave, titulo, slotMatch, slotsSem, ofertas }) {
  const libres = slotsSem.filter((s) => !s.clave && !s.rama);
  const btns = [];

  if (slotMatch) {
    const bloqueado = slotMatch.status === "aprobada" || slotMatch.inHorario || slotMatch.status === "reprobada";
    if (!bloqueado) {
      btns.push(`<button type="button" class="opt-btn quitar" data-opt-acc="soltar" data-slot="${esc(slotMatch.id)}" title="Quitar asignación del lugar ${esc(slotMatch.label)}">✕ Soltar ${esc(slotMatch.label)}</button>`);
    }
  } else if (libres.length) {
    libres.forEach((sl) => {
      btns.push(`<button type="button" class="opt-btn elegir" data-opt-acc="elegir" data-slot="${esc(sl.id)}" data-clave="${esc(clave)}" data-titulo="${esc(titulo)}" title="Apartar esta materia en ${esc(sl.label)}">+ Elegir ${esc(sl.label)}</button>`);
    });
  } else {
    btns.push(`<span class="opt-lleno" title="Todos los lugares de ${sem}.° ya tienen optativa asignada">${sem}.° completo</span>`);
  }

  if (ofertas.length) {
    const abierta = optState.abiertas.has(clave);
    btns.push(`<button type="button" class="opt-btn grupos ${abierta ? "on" : ""}" data-opt-acc="grupos" data-clave="${esc(clave)}">${abierta ? "Ocultar grupos ▲" : `Ver grupos (${ofertas.length}) ▾`}</button>`);
  }

  return btns.length ? `<div class="paso-acc">${btns.join("")}</div>` : "";
}

function renderGruposExpandidos(clave, sem, titulo, ofertas, slotsSem) {
  if (!optState.abiertas.has(clave) || !ofertas.length) return "";
  const slotAsignado = slotsSem.find((s) => s.clave === clave || (!s.clave && s.rama && normRama(s.rama) === normRama(titulo)));

  return `
    <div class="opt-grupos">
      <div class="opt-grupos-head">
        <span><b>${esc(clave)}</b> · ${ofertas.length} oferta${ofertas.length === 1 ? "" : "s"} este periodo</span>
        <small>${slotAsignado ? `Se agregará al lugar <b>${esc(slotAsignado.label)}</b>` : "Al agregar se asigna a un lugar libre de " + sem + ".°"}</small>
      </div>
      <div class="opt-grupos-list">
        ${ofertas.map((e) => {
          const m = getMetric(e.profesor);
          const turno = turnoDeGrupo(e.grupo);
          const turnoChip = turno === "V" ? `<span class="tchip tv">🌙 Vesp</span>` : `<span class="tchip tm">☀️ Mat</span>`;
          const inH = state.horario.some(
            (h) => (slotAsignado ? h.sid === slotAsignado.id : !!OPT_SLOTS[h.sid]) &&
              h.maestro === e.profesor && (h.grupo || "") === e.grupo &&
              (!h.matReal || normRama(h.matReal) === normRama(e.materia))
          );
          return `
            <div class="opt-gcard">
              <div class="opt-gmain">
                <div class="opt-gprof"><a href="${esc(profHref(e.profesor))}" class="prof-link" data-prof="${esc(e.profesor)}">${esc(e.profesor)}</a> ${turnoChip}</div>
                <div class="opt-gmeta">${esc(e.grupo)} · Ed. ${esc(e.edificio)} · Salón ${esc(e.salon)} ${cupoBadge(e.grupo, e.materia)}</div>
                <div class="opt-gses">${esc(sesionesText(e.sesiones))}</div>
                ${miniMetrics(m)}
              </div>
              <button type="button" class="addBtn ${inH ? "added" : ""}" data-opt-acc="horario" data-oid="${e.id}" data-sem="${sem}" data-clave="${esc(clave)}" data-titulo="${esc(titulo)}">
                ${inH ? "✓ En horario" : "+ Horario"}
              </button>
            </div>`;
        }).join("")}
      </div>
    </div>`;
}

function coincideBusqueda(textos, ofertasList, qNorm) {
  if (!qNorm) return true;
  if (textos.some((t) => normRama(t).includes(qNorm))) return true;
  return ofertasList.some((e) => normRama(e.profesor).includes(qNorm) || normRama(e.grupo).includes(qNorm));
}

function asegurarBarraOptativas(slots, porRamas) {
  let tools = rutasOptEl.querySelector(".opt-tools");
  const modoKey = porRamas ? "isc" : "plano";
  if (tools && tools.dataset.modo === modoKey) return;

  const chips = [
    ["todas", "Todas"],
    ["elegidas", "Mis elegidas"],
    ["con-oferta", "Con grupos abiertos"],
    ...(!porRamas ? [["sem6", "6.° sem"], ["sem7", "7.° sem"]] : []),
  ];

  rutasOptEl.innerHTML = `
    <div id="optResumen"></div>
    <div class="opt-tools" data-modo="${modoKey}">
      <input type="search" id="optSearch" class="opt-search" placeholder="Buscar rama, materia, clave o profesor..." value="${esc(optState.q)}" aria-label="Buscar optativas">
      <div class="opt-filtros">
        ${chips.map(([k, lbl]) => `<button type="button" class="opt-fbtn ${optState.filtro === k ? "on" : ""}" data-opt-filtro="${k}">${lbl}</button>`).join("")}
      </div>
      <span class="opt-vis" id="optVis"></span>
    </div>
    <div id="optBody"></div>`;
}

function renderOptResumen(slots, porRamas) {
  const el = document.getElementById("optResumen");
  if (!el) return;
  const elegidas = slots.filter((s) => s.rama || s.clave);
  const fuera = porRamas && typeof optativasFueraDeTrayectoria === "function" ? optativasFueraDeTrayectoria() : [];

  const resumen = elegidas.length === 0
    ? `<div class="opt-resumen empty">Aún no eliges optativas. Usa <b>+ Elegir</b> en cualquier tarjeta o abre <b>Ver grupos</b> para añadirla directo a tu horario.</div>`
    : `<div class="opt-resumen">
        <div class="opt-count">${elegidas.length} de ${slots.length} optativas asignadas</div>
        <div class="opt-pills">${elegidas.map((s) =>
          `<span class="opt-pill ${s.status === "aprobada" ? "apro" : s.inHorario ? "hor" : ""}"><b>${esc(s.label)}</b> ${esc(s.rama || s.clave)}</span>`
        ).join("")}</div>
      </div>`;

  const alerta = fuera.length
    ? `<div class="over-warn avisos opt-alerta"><b>⚠️ Trayectoria mixta en 7.°:</b> ${fuera.map((f) => `${esc(f.nombre)} es de <i>${esc(f.rama)}</i> (en 6.° elegiste ${f.ramas6.map(esc).join(", ")})`).join("; ")}.</div>`
    : "";

  el.innerHTML = resumen + alerta;
}

// ISC: 14 rutas horizontales 6.° -> 7.° en grid compacto de 2 columnas
function renderRutasISC(slots, ofertasMap, qNorm) {
  const slots6 = slots.filter((s) => s.sem === 6);
  const slots7 = slots.filter((s) => s.sem === 7);
  let visibles = 0;

  const cards = ESPECIALIZACIONES.map((esp) => {
    const sem6 = esp.materias.find((m) => m.sem === 6);
    const sem7 = esp.materias.find((m) => m.sem === 7);
    const of6 = ofertasMap.get(sem6.clave) || [];
    const of7 = ofertasMap.get(sem7.clave) || [];

    const matchSlot = (semSlots, clave) => semSlots.find(
      (s) => s.clave === clave || (!s.clave && s.rama && normRama(s.rama) === normRama(esp.nombre))
    );
    const m6 = matchSlot(slots6, sem6.clave);
    const m7 = matchSlot(slots7, sem7.clave);
    const enRama = !!(m6 || m7);
    const conOferta = of6.length > 0 || of7.length > 0;

    if (optState.filtro === "elegidas" && !enRama) return "";
    if (optState.filtro === "con-oferta" && !conOferta) return "";
    if (!coincideBusqueda([esp.nombre, sem6.nombre, sem6.en, sem6.clave, sem7.nombre, sem7.en, sem7.clave], of6.concat(of7), qNorm)) return "";

    visibles++;
    const chipsEleg = [m6?.label, m7?.label].filter(Boolean).join(" + ");

    return `
      <article class="ruta ${enRama ? "elegida" : ""}">
        <header class="ruta-head">
          <span class="ruta-badge">${esc(esp.icono)}</span>
          <span class="ruta-name">${esc(esp.nombre)}</span>
          ${enRama ? `<span class="ruta-chip">✓ ${esc(chipsEleg)}</span>` : ""}
        </header>
        <div class="ruta-pasos">
          <div class="ruta-paso sem6 ${m6 ? "active" : ""}">
            <div class="ruta-paso-top">
              <span class="ruta-paso-tag">6.° SEM · ${esc(sem6.clave)}</span>
              ${resumenOfertaPill(of6)}
            </div>
            <div class="ruta-paso-name">${esc(sem6.nombre)}${botonMateria(sem6.clave)}</div>
            <div class="ruta-paso-en">${esc(sem6.en)}</div>
            ${estadoPasoBadge(m6)}
            ${accionesDePaso({ sem: 6, clave: sem6.clave, titulo: esp.nombre, slotMatch: m6, slotsSem: slots6, ofertas: of6 })}
          </div>
          <div class="ruta-flecha">→</div>
          <div class="ruta-paso sem7 ${m7 ? "active" : ""}">
            <div class="ruta-paso-top">
              <span class="ruta-paso-tag">7.° SEM · ${esc(sem7.clave)}</span>
              ${resumenOfertaPill(of7)}
            </div>
            <div class="ruta-paso-name">${esc(sem7.nombre)}${botonMateria(sem7.clave)}</div>
            <div class="ruta-paso-en">${esc(sem7.en)}</div>
            ${estadoPasoBadge(m7)}
            ${accionesDePaso({ sem: 7, clave: sem7.clave, titulo: esp.nombre, slotMatch: m7, slotsSem: slots7, ofertas: of7 })}
          </div>
        </div>
        ${renderGruposExpandidos(sem6.clave, 6, esp.nombre, of6, slots6)}
        ${renderGruposExpandidos(sem7.clave, 7, esp.nombre, of7, slots7)}
      </article>`;
  }).filter(Boolean);

  return { visibles, total: ESPECIALIZACIONES.length, html: cards.length ? `<div class="rutas-grid">${cards.join("")}</div>` : "" };
}

function iniciales(nombre) {
  const largas = String(nombre).split(/[\s-]+/).filter((w) => w.length > 3);
  const base = largas.length ? largas : String(nombre).split(/[\s-]+/);
  return base.slice(0, 2).map((w) => w[0].toUpperCase()).join("") || "··";
}

// IA / LCD: tarjetas limpias por optativa real, sin cajas vacías cuando solo existe en 6.° o en 7.°
function renderCatalogoPlano(slots, ofertasMap, qNorm) {
  const porNombre = new Map();
  PLAN_ACTIVO.optativas.forEach((o) => {
    if (!porNombre.has(o.nom)) porNombre.set(o.nom, { nom: o.nom, cr: o.cr, items: [] });
    porNombre.get(o.nom).items.push(o);
  });

  const lista = [...porNombre.values()];
  let visibles = 0;

  const cards = lista.map((g) => {
    const pasos = g.items.map((item) => {
      const slotsSem = slots.filter((s) => s.sem === item.sem);
      const match = slotsSem.find(
        (s) => s.clave === item.clave || (!s.clave && s.rama && normRama(s.rama) === normRama(g.nom))
      );
      const ofertas = ofertasMap.get(item.clave) || [];
      return { item, slotsSem, match, ofertas };
    });

    const elegida = pasos.find((p) => p.match);
    const conOferta = pasos.some((p) => p.ofertas.length > 0);
    const todasOfertas = pasos.flatMap((p) => p.ofertas);

    if (optState.filtro === "elegidas" && !elegida) return "";
    if (optState.filtro === "con-oferta" && !conOferta) return "";
    if (optState.filtro === "sem6" && !pasos.some((p) => p.item.sem === 6)) return "";
    if (optState.filtro === "sem7" && !pasos.some((p) => p.item.sem === 7)) return "";
    if (!coincideBusqueda([g.nom, ...pasos.map((p) => p.item.clave)], todasOfertas, qNorm)) return "";

    visibles++;
    const chipsEleg = pasos.map((p) => p.match?.label).filter(Boolean).join(" + ");
    const clavePrincipal = g.items[0].clave;

    return `
      <article class="ruta ${elegida ? "elegida" : ""}">
        <header class="ruta-head">
          <span class="ruta-badge">${esc(iniciales(g.nom))}</span>
          <span class="ruta-name">${esc(g.nom)}${botonMateria(clavePrincipal)}</span>
          ${elegida ? `<span class="ruta-chip">✓ ${esc(chipsEleg)}</span>` : ""}
        </header>
        <div class="ruta-pasos ${pasos.length === 1 ? "unico" : ""}">
          ${pasos.map((p, idx) => `
            ${idx > 0 ? `<div class="ruta-flecha">o</div>` : ""}
            <div class="ruta-paso sem${p.item.sem} ${p.match ? "active" : ""}">
              <div class="ruta-paso-top">
                <span class="ruta-paso-tag">${p.item.sem}.° SEM · ${esc(p.item.clave)} · ${fmt(g.cr)} cr</span>
                ${resumenOfertaPill(p.ofertas)}
              </div>
              ${estadoPasoBadge(p.match)}
              ${accionesDePaso({ sem: p.item.sem, clave: p.item.clave, titulo: g.nom, slotMatch: p.match, slotsSem: p.slotsSem, ofertas: p.ofertas })}
            </div>`).join("")}
        </div>
        ${pasos.map((p) => renderGruposExpandidos(p.item.clave, p.item.sem, g.nom, p.ofertas, p.slotsSem)).join("")}
      </article>`;
  }).filter(Boolean);

  return {
    visibles,
    total: lista.length,
    html: cards.length
      ? `<div class="opt-nota">En ${esc(CARRERA)} cada optativa pertenece al semestre que marca el mapa curricular (6.°: ${slots.filter((s) => s.sem === 6).map((s) => s.label).join("/")} · 7.°: ${slots.filter((s) => s.sem === 7).map((s) => s.label).join("/")}).</div>
         <div class="rutas-grid">${cards.join("")}</div>`
      : "",
  };
}

function renderOptativas() {
  if (!rutasOptEl) return;
  const slots = leerSlotsOptativas();
  const porRamas = CARRERA === "ISC" && typeof ESPECIALIZACIONES !== "undefined";

  const t = document.getElementById("optTitle");
  const sub = document.getElementById("optSub");
  if (t) t.textContent = porRamas ? "Optativas — Rutas de especialización" : "Optativas";
  if (sub) {
    const labels = slots.map((s) => s.label);
    sub.textContent = porRamas
      ? "Cada rama tiene una materia en 6.° semestre (A1 o B1) y otra en 7.° (A2 o B2). Elige ruta o revisa grupos abiertos este periodo."
      : `Llevas ${labels.length} optativas: ${labels.slice(0, -1).join(", ")} y ${labels[labels.length - 1]}. Consulta oferta y asígnalas directo aquí.`;
  }

  asegurarBarraOptativas(slots, porRamas);
  renderOptResumen(slots, porRamas);

  // Sincronizar botón activo de filtro sin reconstruir el input de búsqueda
  rutasOptEl.querySelectorAll(".opt-fbtn").forEach((b) => {
    b.classList.toggle("on", b.dataset.optFiltro === optState.filtro);
  });

  const ofertasMap = ofertasPorClave();
  const qNorm = normRama(optState.q);
  const res = porRamas
    ? renderRutasISC(slots, ofertasMap, qNorm)
    : renderCatalogoPlano(slots, ofertasMap, qNorm);

  const visEl = document.getElementById("optVis");
  if (visEl) visEl.textContent = `${res.visibles} de ${res.total}`;

  const bodyEl = document.getElementById("optBody");
  if (bodyEl) {
    bodyEl.innerHTML = res.html || `<div class="drop-empty big">Ninguna optativa coincide con el filtro actual.</div>`;
  }
}

// ---------- Interacciones delegadas en #rutasOpt ----------
if (rutasOptEl) {
  rutasOptEl.addEventListener("input", (e) => {
    if (e.target.id !== "optSearch") return;
    optState.q = e.target.value;
    renderOptativas();
  });

  rutasOptEl.addEventListener("click", (e) => {
    const prof = e.target.closest(".prof-link");
    if (prof) {
      if (profClick(e) && typeof showProfDetail === "function") showProfDetail(prof.dataset.prof);
      return;
    }

    const fbtn = e.target.closest("[data-opt-filtro]");
    if (fbtn) {
      optState.filtro = fbtn.dataset.optFiltro;
      renderOptativas();
      return;
    }

    const btn = e.target.closest("[data-opt-acc]");
    if (!btn) return;
    const acc = btn.dataset.optAcc;

    if (acc === "grupos") {
      const clv = btn.dataset.clave;
      if (optState.abiertas.has(clv)) optState.abiertas.delete(clv);
      else optState.abiertas.add(clv);
      renderOptativas();
      return;
    }

    if (acc === "elegir") {
      const slotId = btn.dataset.slot;
      const slot = OPT_SLOTS[slotId];
      if (!slot) return;
      setSub(slotId, { name: nombreParaSlot(slot.label, btn.dataset.titulo), clave: btn.dataset.clave });
      if (typeof sincronizarFilas === "function") sincronizarFilas();
      renderOptativas();
      return;
    }

    if (acc === "soltar") {
      const slotId = btn.dataset.slot;
      const slot = OPT_SLOTS[slotId];
      if (!slot || !state.subjects[slotId]) return;
      delete state.subjects[slotId].clave;
      state.subjects[slotId].name = slot.defName;
      save();
      const rowName = document.querySelector(`.subject[data-id="${slotId}"] .name`);
      if (rowName) {
        rowName.innerHTML = esc(slot.defName) + `<span class="opttag">${esc(slot.label)}</span>` +
          (typeof difBadge === "function" ? difBadge(slot.defName) : "") +
          (typeof botonMateria === "function" ? botonMateria("") : "");
      }
      if (typeof sincronizarFilas === "function") sincronizarFilas();
      renderOptativas();
      return;
    }

    if (acc === "horario") {
      const oid = Number(btn.dataset.oid);
      const sem = Number(btn.dataset.sem);
      const clave = btn.dataset.clave;
      const titulo = btn.dataset.titulo;
      const entry = schedActual().find((o) => o.id === oid);
      if (!entry) return;

      const slots = leerSlotsOptativas().filter((s) => s.sem === sem);
      let target = slots.find((s) => s.clave === clave || (!s.clave && s.rama && normRama(s.rama) === normRama(titulo)));
      const estabaLibre = !target;
      if (!target) target = slots.find((s) => !s.clave && !s.rama);
      if (!target) {
        alert(`Tus lugares de ${sem}.° (${slots.map((s) => s.label).join(" y ")}) ya están ocupados por otras optativas. Suelta uno primero para agregar esta materia.`);
        return;
      }

      const prevRec = state.subjects[target.id] ? Object.assign({}, state.subjects[target.id]) : null;
      if (estabaLibre) {
        const nomSlot = typeof nombreDeSlot === "function"
          ? nombreDeSlot(target.id, entry.materia)
          : nombreParaSlot(target.label, titulo);
        setSub(target.id, { name: nomSlot, clave });
      }

      const m = target.id.match(/^s(\d+)-(\d+)$/);
      if (!m) return;
      const item = armarItemHorario(entry, Number(m[1]), Number(m[2]));
      const estabaEnH = state.horario.some((h) => h.sid === target.id && h.maestro === item.maestro && (h.grupo || "") === item.grupo);
      toggleHorario(item, btn);
      const ahoraEnH = state.horario.some((h) => h.sid === target.id && h.maestro === item.maestro && (h.grupo || "") === item.grupo);

      // Si toggleHorario rechazó agregar (cupo/ventana/duplicado) y el slot era nuevo, revertirlo
      if (estabaLibre && !estabaEnH && !ahoraEnH) {
        if (prevRec) state.subjects[target.id] = prevRec;
        else delete state.subjects[target.id];
        save();
      }

      if (typeof sincronizarFilas === "function") sincronizarFilas();
      renderOptativas();
    }
  });
}
