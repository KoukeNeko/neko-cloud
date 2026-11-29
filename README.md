# Neko Cloud

[![CI](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml/badge.svg)](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/KoukeNeko/neko-cloud)](https://github.com/KoukeNeko/neko-cloud/releases)
![Status: WIP](https://img.shields.io/badge/status-WIP-orange)

> [!WARNING]
> **WIP（開發進行中）**：本專案目前仍處於早期積極開發階段，設定格式、資料庫結構與各平台客戶端仍可能調整。部署或升級前請先備份重要資料及 PostgreSQL 資料庫（`pgdata`）。

Neko Cloud 是部署於 NAS 的檔案、相片與裝置備份服務。伺服器從 NAS 上的既有資料夾建立索引，保留原始檔案與目錄結構。使用者可透過內建網頁管理檔案、編輯相簿及建立分享連結，也可從手機或 Windows 電腦備份檔案至 NAS。

[NAS 安裝](#nas-安裝) · [首次設定](#首次設定) · [掛載多個資料夾](#掛載多個資料夾) · [更新與維護](#更新與維護) · [疑難排解](#疑難排解) · [客戶端](#客戶端) · [開發](#開發)

<a name="install-docker"></a>

## NAS 安裝

部署前，請確認 NAS 支援下表所列的 Docker Compose 工具，並準備要掛載的共享資料夾。本指南使用 GitHub Actions 發布至 GHCR 的公開映像，支援 `linux/amd64`（x86-64）及 `linux/arm64`（AArch64）。[v0.0.22 發布資訊](https://github.com/KoukeNeko/neko-cloud/releases/tag/v0.0.22)

| 平台 | 安裝入口 | NAS 媒體路徑範例 |
| --- | --- | --- |
| Synology 群暉 | DSM Container Manager → 專案 | `/volume1/homes`、`/volume1/music` |
| QNAP 威聯通 | Container Station 3 → Applications | `/share/Multimedia` |
| ASUSTOR 華芸 | Portainer CE → Stacks | `/volume1/Media` |
| TerraMaster 鐵威馬 | Docker Manager / Container Manager → Projects | `/Volume1/Media` |
| UGREEN 綠聯 | UGOS Pro Docker → Project | `/volume1/Media` |
| TrueNAS | Apps → Install via YAML | `/mnt/tank/media` |
| Unraid | Compose Manager Plus → Compose | `/mnt/user/Media` |
| OpenMediaVault | Services → Compose → Files | `/srv/dev-disk-by-uuid-…/Media` |
| [其他 NAS 或 Linux](#指令列安裝) | Docker Compose v2 | `/srv/media` |

請使用 NAS 上已存在的絕對路徑，並將掛載範圍限定在需要存取的共享資料夾。上傳、裝置備份、移動及刪除操作需要對應資料夾的寫入權限。

### 圖形介面用的 Compose YAML

下方的 `docker-compose.yml` 包含 PostgreSQL、Neko Cloud（`nekod` 提供 API，`web` 提供網頁，`worker` 負責掃描、縮圖與索引）、ML 服務、一鍵更新服務（`updater`）及兩個 Synology 共享資料夾掛載。可將同一份檔案用於 NAS 的 Compose 專案編輯器或[指令列部署](#指令列安裝)。

1. 映像標籤已固定在支援一鍵更新的版本 `${NEKO_VERSION:-0.0.22}`（若要部署其他版本，可在 [GitHub Releases](https://github.com/KoukeNeko/neko-cloud/releases) 查看版號並調整 `NEKO_VERSION` 和 `NEKO_UPDATER_VERSION`）。日後從 Web／App 點擊「更新伺服器」時，系統會把新版寫入同目錄 `.env` 內的 `NEKO_VERSION`。
2. 將兩處 `REPLACE_WITH_HEX_PASSWORD` 替換為同一組隨機資料庫密碼。可執行 `openssl rand -hex 24` 產生十六進位字串，直接用於資料庫連線網址。
3. 調整 `updater` 的專案路徑、名稱與掛載（若不需從網頁／App 一鍵更新，可整個省略 `updater`、`NEKO_UPDATE_DIR` 及 `updatedata`）：
   - `NEKO_UPDATE_PROJECT_DIR` 與掛載 `/volume1/docker/neko-cloud:/volume1/docker/neko-cloud` 的**左右兩端**都必須填入 NAS 上實際的專案資料夾絕對路徑（容器內的 Compose 須透過相同路徑交由主機 Docker 執行並寫入 `.env`）。
   - `NEKO_UPDATE_PROJECT_NAME` 填入專案名稱（預設 `neko-cloud`），`NEKO_UPDATE_COMPOSE_FILE` 填入實際檔名（Synology Container Manager 新增專案時常存成 `compose.yaml`，而非 `docker-compose.yml`）。
   - 其餘兩個掛載中，`updatedata:/updates` 用於和 `nekod` 傳遞更新狀態，`/var/run/docker.sock` 用於控制 Docker 重建容器（僅掛載給 `updater`）。
4. 在 `services.nekod.volumes` 中設定共享資料夾。冒號左側填入 NAS 的絕對路徑，右側填入容器內的掛載路徑，每個資料夾一行並指定不同的 `/media` 子路徑；保留 `nekodata:/data` 以保存縮圖和地名資料。`services.worker.volumes` 須列出完全相同的資料夾與 `nekodata:/data`。
5. 若 NAS 的 `8080` 連接埠已被占用，將 `8080:8080` 調整為 `9080:8080`，並使用 `9080` 存取網頁。

```yaml
services:
  db:
    image: postgres:17-alpine
    restart: unless-stopped
    environment:
      POSTGRES_USER: neko
      POSTGRES_PASSWORD: "REPLACE_WITH_HEX_PASSWORD"
      POSTGRES_DB: neko
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD", "pg_isready", "-U", "neko"]
      interval: 5s
      retries: 10

  nekod:
    image: ghcr.io/koukeneko/neko-cloud:${NEKO_VERSION:-0.0.22}
    restart: unless-stopped
    stop_grace_period: 30s
    depends_on:
      db:
        condition: service_healthy
      ml:
        condition: service_healthy
    environment:
      NEKO_DATABASE_URL: "postgres://neko:REPLACE_WITH_HEX_PASSWORD@db:5432/neko"
      NEKO_ROLE: api
      NEKO_WEB_URL: "http://web:8080"
      NEKO_ML_URL: "http://ml:3003"
      NEKO_UPDATE_DIR: /updates
    ports:
      - "8080:8080"
    volumes:
      - nekodata:/data
      - updatedata:/updates
      - "/volume1/homes:/media/homes"
      - "/volume1/music:/media/music"

  web:
    image: ghcr.io/koukeneko/neko-cloud:${NEKO_VERSION:-0.0.22}
    restart: unless-stopped
    environment:
      NEKO_ROLE: web

  worker:
    image: ghcr.io/koukeneko/neko-cloud:${NEKO_VERSION:-0.0.22}
    restart: unless-stopped
    stop_grace_period: 30s
    depends_on:
      db:
        condition: service_healthy
      ml:
        condition: service_healthy
    environment:
      NEKO_DATABASE_URL: "postgres://neko:REPLACE_WITH_HEX_PASSWORD@db:5432/neko"
      NEKO_ROLE: worker
      NEKO_ML_URL: "http://ml:3003"
    volumes:
      - nekodata:/data
      - "/volume1/homes:/media/homes"
      - "/volume1/music:/media/music"

  ml:
    image: ghcr.io/koukeneko/neko-cloud-ml:${NEKO_VERSION:-0.0.22}
    restart: unless-stopped
    volumes:
      - mlmodels:/models
    healthcheck:
      test:
        - CMD
        - python
        - -c
        - "import urllib.request; urllib.request.urlopen('http://127.0.0.1:3003/health', timeout=3).close()"
      interval: 10s
      timeout: 5s
      retries: 6
      start_period: 30m

  updater:
    image: ghcr.io/koukeneko/neko-cloud:updater-${NEKO_UPDATER_VERSION:-0.0.22}
    restart: unless-stopped
    environment:
      NEKO_UPDATE_PROJECT_DIR: /volume1/docker/neko-cloud
      NEKO_UPDATE_PROJECT_NAME: neko-cloud
      NEKO_UPDATE_COMPOSE_FILE: docker-compose.yml
    volumes:
      - updatedata:/updates
      - /var/run/docker.sock:/var/run/docker.sock
      - /volume1/docker/neko-cloud:/volume1/docker/neko-cloud

volumes:
  pgdata:
  nekodata:
  mlmodels:
  updatedata:
```

### 各品牌 NAS 安裝步驟

依你使用的 NAS 品牌展開對應說明：

<details>
<summary><strong>Synology 群暉</strong> — DSM Container Manager（含 Cloudflare Tunnel 設定）</summary>

1. 在 DSM 的 **套件中心**安裝並開啟 **Container Manager**。在 File Station 建立專案目錄，例如 `docker/neko-cloud`。
2. 選擇 **專案 → 新增**，將專案命名為 `neko-cloud`，並指定專案目錄。選擇建立 Compose 檔案，貼上[完整 YAML](#圖形介面用的-compose-yaml)。
3. 在 **網頁入口設定** 頁面，若使用 Compose 的連接埠對應直接從區網存取，保留 **透過 Web Station 建立網頁入口** 未勾選，然後選擇 **下一步**。若要由 Web Station 提供網頁入口，則勾選該選項，後端選擇 `nekod`、`8080`、`HTTP`。此處的 `8080` 是容器連接埠。
4. 完成精靈並啟動專案。區網直連的預設網址為 `http://NAS-IP:8080`。若已變更主機連接埠，請使用調整後的連接埠。完成[首次設定](#首次設定)時勾選 `homes` 與 `music`，將兩個資料夾加入索引。

`/volume1/homes` 包含各 DSM 帳號的家目錄。若只需索引單一帳號的檔案，請將掛載的主機路徑指定為 `/volume1/homes/帳號名稱`。

首次啟動時，`nekod` 會等候 ML 模型下載及載入完成，之後才提供網頁服務。[ML 服務](#ml-服務)

操作介面見 [Synology Container Manager 專案文件](https://kb.synology.com/en-global/DSM/help/ContainerManager/docker_project)。

#### Synology Cloudflare Tunnel

DSM 上的 Cloudflare Tunnel 套件可連線到 NAS 本機的 Compose 連接埠。保留專案的 bridge 網路，並在 `services.nekod.ports` 指定主機連接埠。若只透過 Tunnel 對外提供服務，可使用以下設定。

```yaml
ports:
  - "127.0.0.1:8890:8080"
```

重新部署後，在 NAS 上執行 `curl -fsS http://127.0.0.1:8890/api/health`，確認回傳 Neko Cloud 的 JSON。接著將 Cloudflare Published application 的 Service URL 設為 `http://127.0.0.1:8890`。若也需要讓區網裝置直連，可將主機側改綁 NAS 的區網 IP，再讓 Tunnel 使用同一個 IP。

為確保手機掃碼配對與公開分享連結能帶入你的對外網址，進入網頁後請到 **管理 → 連線與裝置 → 方式二：一般標準連線**，在「外網公開網址」填入 Cloudflare 對外網址（例如 `https://nas.example.com`），勾選 **信任反向代理標頭 `X-Forwarded-Proto`** 並儲存設定（亦可預先在 Compose `nekod.environment` 設定 `NEKO_PUBLIC_URL` 與 `NEKO_TRUST_PROXY: "1"`）。

若本機連線失敗或被 DSM 防火牆攔截容器內網，請參考[疑難排解](#疑難排解)。若 Tunnel 指向 Web Station 的入口連接埠（例如 `8889`）卻收到 404 或自訂錯誤頁，請先確認該入口有對應至 `nekod`，或改用上述 Compose 連接埠對應。

</details>

<details>
<summary><strong>QNAP 威聯通</strong> — Container Station 3</summary>

1. 在 QTS 或 QuTS hero 的 **App Center** 安裝並開啟 **Container Station 3**。
2. 選擇 **Applications → Create**，將專案命名為 `neko-cloud`，貼上[完整 YAML](#圖形介面用的-compose-yaml)。將掛載來源指定為 `/share/Multimedia` 等本機共享路徑。若容器無法讀取檔案，可在 NAS 終端機執行 `readlink -f /share/Multimedia`，再使用該指令回傳的實際路徑。
3. 選擇 **Validate** 驗證設定。建立專案後，確認 `db` 與 `nekod` 均已啟動。若 QTS 管理介面已使用 `8080`，部署前請將連接埠對應調整為 `9080:8080`。

操作介面見 [QNAP Container Station 3 指南](https://www.qnap.com/en-us/how-to/tutorial/article/how-to-use-container-station-3)。

</details>

<details>
<summary><strong>ASUSTOR 華芸</strong> — Portainer CE</summary>

1. 在 ADM 的 **App Central** 安裝 **Docker Engine** 和 **Portainer CE**，開啟 Portainer 並完成初始登入。
2. 選擇 NAS 的本機 Docker 環境，開啟 **Stacks → Add stack → Web editor**。
3. 將 Stack 命名為 `neko-cloud`，貼上[完整 YAML](#圖形介面用的-compose-yaml)，確認共享資料夾的掛載路徑後選擇 **Deploy the stack**。

套件與操作介面見 [ASUSTOR Portainer CE](https://www.asustor.com/en/app_central/app_detail?id=1188)及 [Portainer Stack 文件](https://docs.portainer.io/user/docker/stacks/add)。

</details>

<details>
<summary><strong>TerraMaster 鐵威馬</strong> — TOS Docker / Container Manager</summary>

1. 在 TOS **App Center** 安裝容器工具。TOS 6 使用 **Docker Manager**，TOS 7 使用 **Container Manager**。
2. 選擇 **Projects → Add**，將專案命名為 `neko-cloud`，指定專案目錄後選擇 **Create YAML File**。
3. 貼上[完整 YAML](#圖形介面用的-compose-yaml)，並填入媒體資料夾的實際路徑。路徑區分大小寫，例如 `/Volume1`。驗證設定後選擇 **Apply**，並確認專案已啟動。

操作介面見 [TOS 6 Docker Manager](https://help.terra-master.com/docs/TOS6/application/docker-manager/)及 [TOS 7 Container Manager](https://help.terra-master.com/docs/TOS7/application/container-manager)。

</details>

<details>
<summary><strong>UGREEN 綠聯</strong> — UGOS Pro Docker</summary>

1. 在 UGOS Pro 的 **App Center** 安裝 **Docker**。在 **Files** 選取要掛載的共享資料夾，使用 **Copy storage path** 取得本機路徑。
2. 開啟 **Docker → Project → Create**，將專案命名為 `neko-cloud`。
3. 將[完整 YAML](#圖形介面用的-compose-yaml)貼到 **Compose configuration**，填入共享資料夾的路徑後選擇 **Deploy**。在 **Container** 頁面確認 `db` 與 `nekod` 均已啟動。

操作介面見 [UGOS Pro Compose 專案指南](https://support.ugnas.com/detail/article/en-US/411)及 [掛載路徑說明](https://support.ugnas.com/detail/article/en-US/487)。

</details>

<details>
<summary><strong>TrueNAS</strong> — Apps (Install via YAML)</summary>

1. 使用 TrueNAS SCALE 24.10 或更新版本。在 **Apps** 選擇應用程式儲存池，再於 **Datasets** 確認媒體資料集的路徑，例如 `/mnt/tank/media`。
2. 開啟 **Apps → Discover Apps**，從右上方選單選擇 **Install via YAML**。將應用程式命名為 `neko-cloud`，貼上[完整 YAML](#圖形介面用的-compose-yaml)至 **Custom Config**，然後選擇 **Save**。
3. 確認應用程式狀態為 **Running**。若無法讀取或上傳檔案，請在 **Datasets** 檢查對應資料集的權限及 ACL。

操作介面見 [TrueNAS Custom App 文件](https://www.truenas.com/docs/scale/apps/installcustomappscreens/)。

</details>

<details>
<summary><strong>Unraid</strong> — Compose Manager Plus</summary>

1. 啟動陣列，並在 **Settings → Docker** 開啟 Docker。
2. 透過 **Apps**（Community Applications）安裝社群外掛 **Compose Manager Plus**，取得 Compose 和專案管理介面。
3. 開啟 **Docker → Compose → Add Stack**。若外掛設定為顯示獨立頁籤，請從頂部的 **Compose** 進入。將 Stack 命名為 `neko-cloud`，貼上[完整 YAML](#圖形介面用的-compose-yaml)，並指定 `/mnt/user/` 下的共享資料夾。儲存後選擇 **Compose Up**。

操作介面見 [Unraid Compose Manager Plus](https://ca.unraid.net/apps/compose-manager-plus-0wft8je0ra0zhy)。

</details>

<details>
<summary><strong>OpenMediaVault</strong> — openmediavault-compose</summary>

1. 以下步驟適用於 OMV 7 與 8。在系統中安裝 [OMV-Extras](https://wiki.omv-extras.org/)，於 **System → OMV-Extras** 啟用 **Docker Repo**，再從 **System → Plugins** 安裝 `openmediavault-compose`。
2. 在 **Services → Compose → Settings** 指定存放 Compose 專案檔的共享資料夾，並套用設定。接著在 **Storage → Shared Folders** 確認媒體共享資料夾的絕對路徑。
3. 在 **Services → Compose → Files** 新增 `neko-cloud`，貼上[完整 YAML](#圖形介面用的-compose-yaml)並儲存。選取該項目，選擇 **Up** 啟動專案。

安裝與操作見 OMV-Extras 的 [OMV 7](https://wiki.omv-extras.org/doku.php?id=omv7:docker_in_omv)及 [OMV 8](https://wiki.omv-extras.org/doku.php?id=omv8:docker_in_omv)指南。

</details>

### 指令列安裝

請使用具備 Docker 操作權限的帳號，在 NAS 的 SSH 終端機或 Linux 主機上執行下列指令。部署前先執行 `docker compose version`，確認已安裝 Docker Compose v2。

**單檔部署**。將[完整 YAML](#圖形介面用的-compose-yaml)儲存為 `docker-compose.yml`，設定資料庫密碼及掛載路徑，再於檔案所在目錄執行以下指令。

```sh
docker compose -f docker-compose.yml up -d
```

**透過環境變數部署**。若要啟用選用服務，可使用專案提供的 Compose 檔案與 `.env` 範本。

1. 在 NAS 的持久儲存空間建立專案目錄，下載與伺服器版本相符的設定檔。

   ```sh
   mkdir -p neko-cloud
   cd neko-cloud
   release_url=https://raw.githubusercontent.com/KoukeNeko/neko-cloud/v0.0.22
   curl -fsSL "$release_url/docker-compose.yml" -o docker-compose.yml
   curl -fsSL "$release_url/.env.example" -o .env
   ```

2. 編輯同目錄的 `.env`，設定資料庫密碼及媒體路徑。保留 `NEKO_VERSION=0.0.22` 以使用本指南指定的版本。

   ```dotenv
   NEKO_DB_PASSWORD=REPLACE_WITH_HEX_PASSWORD
   NEKO_MEDIA=/srv/media
   NEKO_BIND=0.0.0.0:8080
   NEKO_VERSION=0.0.22
   NEKO_UPDATER_VERSION=0.0.22
   ```

   `NEKO_MEDIA` 指定掛載到容器 `/media` 的主機資料夾。設定精靈可以選取其中的子資料夾，例如主機上的 `/srv/media/Photos` 會顯示為 `/media/Photos`。若要索引某個共享資料夾的全部內容，請將 `NEKO_MEDIA` 設為 `./media`，建立空的 `media` 目錄，再將共享資料夾掛載至 `/media/library`。[新增掛載的方式](#掛載多個資料夾)

   `NEKO_BIND` 指定主機監聽的 IP 位址與連接埠。若 `8080` 已被占用，可改用 `0.0.0.0:9080`。若要限定在特定區網 IP 監聽，可指定 `192.168.1.10:8080` 等實際位址。

3. 驗證設定、拉取映像並啟動。

   ```sh
   docker compose config --quiet &&
     docker compose pull &&
     docker compose up -d --no-build
   docker compose ps
   ```

## 首次設定

確認 `db` 與 `nekod` 已啟動後，從同一區網開啟 `http://NAS-IP:8080`。請使用 NAS 的區網 IP 和部署時指定的主機連接埠。

1. **建立管理員帳號。**
   - 從同區網直連（例如 `http://NAS-IP:8080`）開啟時，**不需要設定安全碼**；只有透過 Cloudflare Tunnel、反向代理或公網網址進行首次初始化時，頁面才會要求輸入安全碼。
   - **在日誌查看安全碼**：在資料庫尚未建立任何帳號、且未設定 `NEKO_SETUP_TOKEN` 時，`nekod` 會在啟動日誌印出一行 `first-run WAN setup token: <安全碼>`。可在 NAS 管理介面點開 `nekod` 容器的**日誌**查看，或在 SSH 執行：
     ```sh
     docker logs <nekod容器名稱> 2>&1 | grep "setup token"
     # 若使用 Compose 目錄部署，也可用：
     docker compose logs nekod 2>&1 | grep "setup token"
     ```
     若還沒建立帳號但日誌裡找不到這行，重啟一次 `nekod` 容器就會重新產生並印出。
   - **自訂安全碼**：也可預先在 `nekod` 的 `environment` 加上 `NEKO_SETUP_TOKEN` 指定固定安全碼（設定後就不會再於日誌產生亂數碼）。
2. **選擇要索引的資料夾。** 在 `/media` 下勾選資料夾並按下加入。可進入子目錄繼續選取，切換目錄時會保留已勾選的項目。建立索引後，原始檔案仍保留在 NAS 上的原有位置。
3. **連線至 Neko Cloud。** 使用設定精靈中的 QR Code 配對手機，或在客戶端輸入伺服器位址。亦可直接透過網頁瀏覽檔案及相片。若透過 Cloudflare Tunnel 或反向代理從外網開啟精靈，配對 QR Code 預設仍只帶入區網位址；需先在 **管理 → 連線與裝置** 儲存外網公開網址，才會改為 `外網 HTTPS` 與 `區網自動直連`。

管理員可透過 `/#/welcome` 重新開啟設定精靈。

## 掛載多個資料夾

在原有 Compose 檔案的 `services.nekod.volumes` 中，每個 NAS 資料夾使用一行設定。Synology 範例中的 `/volume1/homes:/media/homes` 與 `/volume1/music:/media/music` 分別對應設定精靈中的 `homes` 與 `music`。新增掛載時，請保留已建立索引的容器路徑。[完整 YAML](#圖形介面用的-compose-yaml)

可用相同方式掛載其他磁碟上的資料夾。僅供索引的資料夾可加上 `:ro` 設為唯讀，例如 `"/mnt/disk2/photos:/media/disk2-photos:ro"`。

請將相同的媒體掛載加入 `services.worker.volumes`。儲存並重新部署後，透過設定精靈加入新掛載的資料夾。[首次設定](#首次設定)

## 更新與維護

### 更新映像

更新前請查閱目標版本的發布說明並備份資料。在原有 Compose 專案中執行更新，保留專案名稱及 `pgdata`、`nekodata`、`mlmodels` 資料卷，以沿用既有資料庫、快取與模型。[GitHub Releases](https://github.com/KoukeNeko/neko-cloud/releases)

- **單檔部署**。在 YAML 中更新 `nekod`、`web` 與 `worker` 的映像標籤。若已啟用 ML，請將 `ml` 更新至相同版本。在 NAS 管理介面儲存並重新部署，或於專案目錄執行 `docker compose -f docker-compose.yml up -d`。
- **透過環境變數部署**。更新 `.env` 的 `NEKO_VERSION`，執行 `docker compose pull && docker compose up -d --no-build`。若使用選用服務，請在兩個指令中加入對應的 `--profile`。若發布說明要求更新 Compose 檔案，請保留原專案的環境設定及自訂掛載。

| GHCR 映像 | 用途 |
| --- | --- |
| `ghcr.io/koukeneko/neko-cloud:0.0.22` | 伺服器與內建網頁 |
| `ghcr.io/koukeneko/neko-cloud-ml:0.0.22` | 選用的內容搜尋與人物辨識 |
| `ghcr.io/koukeneko/neko-cloud:updater-0.0.22` | 選用的 Compose 一鍵更新代理 |

`latest` 隨預設分支的建置更新。指定發布版本標籤可固定部署版本。

### 從 Web 或 App 更新伺服器

啟用 Compose 更新服務後，管理員可檢查並套用 GitHub 最新穩定版。更新服務會拉取指定版本的映像並重建 `nekod`、已啟用的 `ml` 與運作中的 `worker`。內建網頁隨 `nekod` 更新。後端重啟期間，網頁與 App 可能暫時無法連線。

有獨立的 `worker` 時，可選擇 **只更新 API 與網頁**：只重建 `nekod` 與 `web`，進行中的掃描與索引不會中斷。`worker` 與 `ml` 繼續執行舊版本，之後在同一頁選擇 **更新背景工作**，將它們更新至 `nekod` 的版本。

| 平台 | 更新入口 |
| --- | --- |
| Web | **管理 → 版本更新** |
| iOS、iPadOS、macOS | **我的帳號 → 伺服器管理 → 總覽 → 伺服器更新** |
| Android | **帳號 → 伺服器更新** |
| Windows | Neko Cloud 或 Neko 相片側邊欄的 **伺服器更新** |

在上述頁面選擇 **檢查更新**，核對版本後選擇 **更新伺服器**（有獨立 `worker` 時為 **全部更新** 或 **只更新 API 與網頁**）。這些入口共用管理員權限與 NAS 上的更新進度。

#### 啟用 Compose 更新服務

既有的 `0.0.1` 部署須先手動升級至包含本功能的版本（`0.0.2` 或更新版本）。更新服務使用單一 Compose 檔案，並要求已部署的 Neko 映像固定在可比較的版本（不可為 `latest`）。NAS 必須能連線到 GitHub 及 GHCR。

- **使用專案的 Compose 檔案**：在 `.env` 將 `NEKO_VERSION` 設為已部署的版本號，並填入 Docker 主機上的絕對專案路徑，例如 `NEKO_UPDATE_PROJECT_DIR=/volume1/docker/neko-cloud`。在原專案目錄執行 `docker compose --profile update up -d --no-build`，並帶入原本已啟用的 profiles。[Compose 檔案](docker-compose.yml)
- **使用 NAS 單檔範例**：新部署可直接使用上方的[完整 YAML](#圖形介面用的-compose-yaml)（已內建 `updater` 與 `${NEKO_VERSION:-0.0.22}`）。既有的 `0.0.1` 專案則比對該範例，補上 `${NEKO_VERSION:-0.0.22}` 映像標籤、`NEKO_UPDATE_DIR: /updates`、`updatedata` 資料卷及 `updater` 服務（確認專案路徑、專案名稱與檔名一致），儲存並重新部署即可。

既有專案要使用 0.0.22 的分開更新，請先更新 `updater` 容器。在原專案的 `.env` 設定 `NEKO_UPDATER_VERSION=0.0.22`。若舊的 NAS YAML 還沒使用 `NEKO_UPDATER_VERSION`，只需把 `services.updater.image` 改為 `ghcr.io/koukeneko/neko-cloud:updater-0.0.22`。在原專案目錄執行 `docker compose pull updater`，再執行 `docker compose up -d --no-deps updater`。之後便可從 Web／App 更新伺服器。

更新服務會在確認服務啟動後把選定版本寫入專案目錄的 `.env`，以便下次重新部署沿用。`updater` 需要三個掛載：`updatedata:/updates` 與 `nekod` 共用狀態（不須備份）、專案目錄雙向同路徑掛載供讀寫 Compose 與 `.env`，以及 `/var/run/docker.sock`（授予 Docker 主機管理權限，僅掛載至 `updater`）。若更新失敗，請查看 `updater` 日誌，再從任一管理入口重新檢查並重試。新版發布說明若要求修改 Compose 結構，請在 NAS 手動套用該變更。

### 備份

| 資料 | 內容與備份方式 |
| --- | --- |
| 掛載到 `/media` 的 NAS 資料夾 | 包含原始檔案、裝置備份及 `.neko-trash/`。使用 NAS 的快照或備份功能保存。 |
| `pgdata` | 包含帳號、相簿、分享、人物及索引。定期匯出 PostgreSQL 資料庫。 |
| 專案設定 | 備份 Compose 檔案及使用中的 `.env`。這些檔案包含資料庫密碼，請存放於僅限管理員存取的位置。 |
| `nekodata` 與 `mlmodels` | 縮圖、地名資料及選用的 ML 模型，可重新產生或下載。 |

在 Compose 專案目錄執行以下指令，將 PostgreSQL 匯出為 SQL 檔案，再將檔案複製至備份位置。若專案由圖形介面管理，可從該介面取得 `db` 容器名稱，在 NAS 的 SSH 終端機執行 `docker exec <db 容器名稱> pg_dump -U neko -d neko`，並將輸出重新導向至備份檔。

```sh
docker compose exec -T db pg_dump -U neko -d neko > "neko-db-$(date +%Y%m%d-%H%M%S).sql"
```

### 選用服務

#### ML 服務

ML 服務提供相片內容搜尋與人物辨識，以 NAS 的 CPU 執行。首次啟動需連網下載約 1 GB 的模型，並將模型快取儲存在 `mlmodels` 資料卷。

單檔部署範例已啟用 ML。健康檢查在 `ml` 容器內執行，使用該容器的回送位址 `http://127.0.0.1:3003/health`。`nekod` 則以服務名稱 `ml` 透過 Compose 內部網路連線，使用 `http://ml:3003`。NAS 的網頁入口使用 `nekod`，無須公開 ML 的 `3003` 連接埠。[完整 Compose YAML](#圖形介面用的-compose-yaml)

在 Container Manager 查看 `ml` 容器日誌。模型載入完成後，日誌會顯示 `neko-ml listening`。

**透過環境變數部署**

在 `.env` 設定 `NEKO_ML_URL=http://ml:3003`。先執行 `docker compose --profile ml up -d --no-build ml` 啟動 ML 服務，待 `ml` 日誌顯示 `neko-ml listening` 後，再執行 `docker compose --profile ml up -d --no-build` 套用至伺服器。

#### 背景處理與外部存取

`nekod` 設為 `NEKO_ROLE: api` 只提供 API，網頁由 `web` 服務（`NEKO_ROLE: web`）提供，掃描、縮圖與索引由 `worker` 服務執行，因此更新 API 或網頁時不會中斷掃描。所有連線仍經由 `nekod`，它會把 `/api` 以外的頁面轉給 `NEKO_WEB_URL` 指定的 `web` 服務。既有專案比對[完整 YAML](#圖形介面用的-compose-yaml)，在 `nekod` 加上 `NEKO_ROLE: api`、`NEKO_WEB_URL` 與 `stop_grace_period: 30s`，再加入 `web` 與 `worker` 服務（`worker` 掛載與 `nekod` 相同的媒體資料夾及 `nekodata:/data`）後重新部署。未設定 `NEKO_ROLE` 的 `nekod` 以 `all` 執行全部工作並提供網頁，不需要 `web` 與 `worker`。[Compose 檔案](docker-compose.yml)

外部網路可透過 HTTPS 反向代理或 VPN 存取。若使用 `caddy` 或 `tailscale` profile，請從對應版本的原始碼套件取得設定檔，並依 Compose 檔案中的說明完成設定。[部署設定檔](deploy/) · [Compose 檔案](docker-compose.yml)

## 疑難排解

先從 NAS 的容器狀態、日誌與本機健康檢查開始定位問題：

```sh
docker compose ps
docker compose logs --tail=100 db nekod
curl -fsS http://127.0.0.1:8080/api/health
```

若專案是透過圖形介面部署，可改用 `docker ps --filter name=neko-cloud` 與 `docker logs --tail=100 <容器名稱>`；若主機連接埠已改為其他埠（如 `8890`），請一併替換檢查網址。

| 症狀 | 可能原因與處理方式 |
| --- | --- |
| `db` 已顯示 `healthy`，但 `nekod` 久為 `starting` / `unhealthy`、無日誌或 `:8080` 回傳 `Connection reset by peer` | 1. **NAS 防火牆攔截容器內網**：在 Synology DSM 若有啟用防火牆且預設為拒絕，Docker bridge 網段（如 `172.18.0.0/16`）之間的連線（`db:5432`、`ml:3003`）會被擋掉。請到 **控制台 → 安全性 → 防火牆 → 編輯規則**（排在最底下的拒絕規則之上），新增**允許**來源子網路 `172.16.0.0` / `255.240.0.0`（涵蓋 Docker 預設私有網段），套用後重啟 `nekod`。<br>2. **首次啟動仍在下載 ML 模型**：若已啟用 `ml`，`nekod` 會等 `ml` 通過健康檢查才開啟 `:8080`。可先檢查 `ml` 日誌是否已顯示 `neko-ml listening`。 |
| `nekod` 日誌顯示 `password authentication failed for user "neko"`（`SQLSTATE 28P01`） | 已初始化過的 `pgdata` 會沿用建置當時的舊密碼；PostgreSQL 在容器內 `127.0.0.1` 預設為 `trust` 免密，從 `nekod` 走容器網路才會觸發 `scram-sha-256` 密碼驗證。請**保留 `pgdata`**，依下方步驟同步資料庫密碼，不要刪除資料庫資料卷。 |
| Cloudflare Tunnel 或反向代理出現 502、404 或 `Connection reset by peer` | 先在 NAS 本機執行 `curl -fsS http://127.0.0.1:<主機埠>/api/health`。若本機正常回傳 `{"status":"ok",...}`，代表問題在代理設定：確認 Tunnel 的 Service URL 指向同一組 IP 與連接埠，且未誤指到未設定對應後端的 Web Station 入口連接埠。 |
| 拉取映像失敗（`no matching manifest` 等） | 確認 NAS 能連線到 `ghcr.io` 與 Docker Hub，並確認主機架構為 `amd64` 或 `arm64`。 |
| `service "ml" refers to undefined volume mlmodels` | 在專案 YAML 中，將 `mlmodels:` 加到最外層 `volumes:` 下，與 `pgdata:`、`nekodata:` 及 `services:` 對齊後重新部署。[完整 YAML](#圖形介面用的-compose-yaml) |
| 資料夾顯示為空或無法上傳／刪除 | 確認主機掛載路徑存在、NAS 權限（或 ACL）正確，且未加上 `:ro` 唯讀掛載。 |

### 同步既有資料庫密碼（保留 `pgdata`）

若修改過 Compose 或 `.env` 中的 `POSTGRES_PASSWORD`／`NEKO_DATABASE_URL` 而觸發 `password authentication failed for user "neko"`：

1. 先確認 Compose 內 `db` 的 `POSTGRES_PASSWORD` 與 `nekod` 的 `NEKO_DATABASE_URL` 密碼一致（且若密碼含有 `@`、`%`、`#` 等字元，建議改用 `openssl rand -hex 24` 產生的純十六進位字串）。
2. 在資料庫容器內把 `neko` 的密碼同步成目前環境變數設定的值，再重啟 `nekod`：

```sh
docker exec <db容器名稱> sh -c 'printf "ALTER USER neko WITH PASSWORD :\047pw\047;\n" | psql -v ON_ERROR_STOP=1 -v pw="$POSTGRES_PASSWORD" -U neko -d neko'
docker restart <nekod容器名稱>
```

也可以透過 `docker compose exec db psql -U neko -d neko` 進入互動介面後執行 `\password neko` 手動設定。

## 客戶端

| 平台 | 使用方式 |
| --- | --- |
| Web | 在瀏覽器開啟 Neko Cloud 伺服器位址。 |
| Windows | 下載並解壓縮 Windows ZIP，執行 `neko-cloud.exe` 或 `neko-photos.exe`。[GitHub Releases](https://github.com/KoukeNeko/neko-cloud/releases) |
| Android | 從成功的 CI 執行紀錄下載 `neko-cloud-android-debug`，或從原始碼建置。[CI 執行紀錄](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml) · [建置說明](docs/reference.md#android-app) |
| macOS | 下載並解壓縮 macOS ZIP，將 `Neko Cloud.app` 移到「應用程式」。[GitHub Releases](https://github.com/KoukeNeko/neko-cloud/releases) · [說明](docs/reference.md#apple-app-ios-ipados-macos) |
| iOS、iPadOS | 使用 Xcode 從原始碼建置。[建置說明](docs/reference.md#apple-app-ios-ipados-macos) |

備份路徑、日期分類、檔案命名與重複檔案的處理方式，請參閱[裝置備份規則](docs/reference.md#backup-rules)。

## 開發

伺服器使用 Go 和 PostgreSQL 17，並提供內建網頁。API 契約與跨平台測試規則收錄於 [shared/](shared/)。

目錄結構、各平台建置方式、客戶端功能及 CI 測試，請參閱[專案參考文件](docs/reference.md)。
