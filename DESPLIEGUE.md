# Despliegue en la nube (Neon + Render + GitHub Pages)

Esta carpeta contiene una copia limpia de **Gestorix**, sin `.env`, sin respaldos privados de usuarios reales y lista para desplegarse en la nube.

> **Importante:** Mantén siempre fuera del repositorio cualquier cadena de conexión real (`DATABASE_URL`), `.env`, contraseñas de SMTP o respaldos con correos reales.

## Cambios incluidos frente al entorno local

1. **`Dockerfile` + `docker-entrypoint-cloud.sh`**: copia `src/`, `importador/` y `data/` dentro de la imagen y adapta el puerto de Apache automáticamente a `$PORT`.
2. **`src/lib/db.php`**: acepta `DATABASE_URL` (Neon, Render, Supabase) además de `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASSWORD` y `DB_SSLMODE`.
3. **Corrección de bitácora**: `sql/00-tablas.sql` y `src/api/admin/bitacora.php` incluyen `'importar_horarios'` y `'periodo_nuevo'`.
4. **Catálogo completo y cuenta demo**: `sql/13-materias-descripciones.sql` incluye descripciones y PDFs; `sql/12-demo.sql` siembra una cuenta demo verificada (`demo@gestorix.escom`, cuya clave de prueba se comparte por separado en Classroom/evaluación).
5. **Script único (`sql/init-nube.sql`)**: consolida `00-tablas.sql` hasta `13-materias-descripciones.sql`.

---

## Despliegue recomendado (gratuito y sin caducidad de BD)

1. **Sube esta carpeta a un repositorio limpio en GitHub** (ej. `Gestorix-Web`):
   ```bash
   git init -b main
   git add .
   git commit -m "Deploy Gestorix cloud-ready"
   git remote add origin https://github.com/<tu-usuario>/Gestorix-Web.git
   git push -u origin main
   ```
2. **Base de datos en Neon (PostgreSQL 17 gratuito sin expiración):**
   - Crea un proyecto en [Neon](https://neon.tech) y copia su cadena `DATABASE_URL` en el panel de Neon (no la guardes en archivos del repo).
   - Carga toda la base con:
     ```bash
     psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/init-nube.sql
     ```
3. **Servicio Web en Render (Docker):**
   - En [Render](https://render.com): **New → Web Service** apuntando a tu repo (`Runtime: Docker`).
   - En **Environment Variables** configura:
     - `DATABASE_URL` = la cadena de conexión de Neon
     - `APP_URL` = la URL pública de Render (ej. `https://gestorix-web.onrender.com`)
     - Opcional para correos reales desde Render Free (puerto 443 HTTPS con [Brevo](https://www.brevo.com)): `BREVO_API_KEY`, `SMTP_FROM` (tu correo verificado en Brevo) y `SMTP_FROM_NAME=Gestorix`.
     - Opcional para SMTP en Docker local o Render de pago: `SMTP_HOST=smtp.gmail.com`, `SMTP_PORT=465`, `SMTP_USER`, `SMTP_PASSWORD`.
   - *(Alternativa rápida de 30 días: usar `render.yaml` como Blueprint para crear Web + BD juntos en Render).*

## Probar localmente con Docker

```bash
cp .env.example .env
docker compose up -d --build
```
La app abrirá en <http://localhost:8080> y pgAdmin en <http://localhost:5051>.
