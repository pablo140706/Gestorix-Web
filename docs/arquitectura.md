# Diagrama de Arquitectura — Gestorix

Este documento describe el despliegue de **Gestorix**, mostrando el recorrido completo:
`Navegador → Sitio web / Túnel → Backend (Apache + PHP) → SGBD (PostgreSQL)`.

---

## 1. Arquitectura en la nube (3.er parcial — Render + Neon + GitHub Pages)

```mermaid
flowchart LR
    U["Navegador del alumno / profesor<br/>(HTTPS)"]
    DNS["DNS / TLS administrado<br/>(onrender.com / neon.tech / github.io)"]
    GHP["GitHub Pages<br/>(Versión estática HTML/CSS/JS/JSON<br/>sin cold start)"]
    RND["Contenedor Docker en Render<br/>Apache 2.4 + PHP 8.2 (PDO_PGSQL)<br/>Escucha en $PORT dinámico"]
    DB["PostgreSQL 17 en Neon<br/>(Red privada / SSL sslmode=require)<br/>Base: gestorix · 26 tablas + 1 vista"]
    MAIL["Brevo API HTTPS (puerto 443)<br/>Verificación y recuperación"]

    U -->|"HTTPS (estático)"| GHP
    U -->|"HTTPS (app completa)"| DNS --> RND
    RND -->|"Consultas preparadas SQL<br/>vía DATABASE_URL (SSL)"| DB
    RND -.->|"Envío de enlaces (HTTPS 443)"| MAIL
```

| Componente | Tecnología y versión | Dónde corre | Función y exposición |
|---|---|---|---|
| **Cliente** | HTML5, CSS3, Vanilla JS (PWA) | Navegador del usuario | Renderiza las 6 vistas, ejecuta validaciones de horario/avance en el cliente y consume JSON por `fetch`. |
| **Versión estática** | HTML/JS + 10 snapshots `.json` | GitHub Pages (`*.github.io`) | Acceso inmediato sin *cold start* para explorar planes, horarios, profesores y PDFs. |
| **Servidor web + API** | Apache HTTP Server + PHP 8.2 (`pdo_pgsql`) | Contenedor Docker (`Dockerfile`) en Render | Sirve `src/`, aplica cabeceras CSP/deflate/SPA (`apache/*.conf`) y expone `src/api/*.php`. |
| **SGBD** | PostgreSQL 17 | Neon (nube administrada) | Almacena catálogo académico, cuentas, avance, horarios, agenda, comentarios y bitácora. Solo acepta conexiones SSL autenticadas. |

---

## 2. Arquitectura local con túnel (2.º parcial — Docker PC + ngrok)

```mermaid
flowchart LR
    U["Navegador externo<br/>(HTTPS)"] -->|"HTTPS · thwarting-earthling-evasive.ngrok-free.dev"| NG["Nube ngrok → Túnel en PC<br/>(reenvía a 127.0.0.1:8080)"]
    NG -->|"HTTP + X-Forwarded-Proto/For"| WEB["Contenedor web (Docker)<br/>Apache + PHP 8.2<br/>127.0.0.1:8080 → :80"]
    WEB -->|"Red interna Docker (DB_HOST=db)<br/>Rol mínimo privilegio: gestorix_app"| DB["Contenedor db (Docker)<br/>PostgreSQL 17 (sin puerto público)"]
    ADM["Administrador en PC<br/>127.0.0.1:5051"] --> PGA["Contenedor pgadmin (Docker)<br/>pgAdmin 4"] -->|"Rol gestorix_admin"| DB
```

- **Ingreso de tráfico:** únicamente mediante HTTPS de **ngrok** hacia `127.0.0.1:8080` (o en la nube, mediante TLS de Render).
- **Aislamiento del SGBD:** PostgreSQL nunca expone puerto a internet; solo responde al backend por red interna o SSL autenticado.
