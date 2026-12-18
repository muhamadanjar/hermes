# Hermes Agent Docker

## Prasyarat

- Docker Engine dengan Docker Compose v2
- OpenSSL

## Buat password dashboard dan secret sesi

Compose membutuhkan `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`, `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD`, dan `HERMES_DASHBOARD_BASIC_AUTH_SECRET` di `.env`. Buat file lokal dengan permission terbatas dan isi password serta secret acak:

```bash
[ -e .env ] || cp .env.example .env
chmod 600 .env
sed -i "s/^HERMES_UID=.*/HERMES_UID=$(id -u)/; s/^HERMES_GID=.*/HERMES_GID=$(id -g)/" .env
sed -i "s/^HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=.*/HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=$(openssl rand -hex 24)/" .env
sed -i "s/^HERMES_DASHBOARD_BASIC_AUTH_SECRET=.*/HERMES_DASHBOARD_BASIC_AUTH_SECRET=$(openssl rand -hex 32)/" .env
```

Perintah ini membuat password acak 24 byte dan secret sesi acak 32 byte dalam format heksadesimal. Jalankan ulang bila ingin mengganti kredensial; perubahan berlaku setelah container dibuat ulang. Jangan bagikan atau commit `.env`.

## Jalankan Hermes

```bash
docker compose up -d
```

Buka dashboard di [http://localhost:9119](http://localhost:9119), lalu masuk menggunakan nama pengguna dari `.env` (`admin` secara default) dan password yang tersimpan di `.env`. Port dashboard hanya terikat ke localhost.

Data persisten dipisah ke `data/` (`/opt/data`), `workspace/` (`/workspace`), dan `secrets/` (`/secrets`, read-only) di dalam container.
