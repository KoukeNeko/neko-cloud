# Neko Cloud

[![CI](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml/badge.svg)](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/KoukeNeko/neko-cloud)](https://github.com/KoukeNeko/neko-cloud/releases)

在自己的 NAS 上管理檔案、相片和裝置備份。Neko Cloud 索引既有資料夾，保留原本的目錄結構。可以用瀏覽器管理檔案與相簿，也能建立分享連結，或從手機和 Windows 備份到 NAS。

[NAS 安裝](#nas-安裝) · [首次設定](#首次設定) · [掛載多個資料夾](#掛載多個資料夾) · [更新與維護](#更新與維護) · [客戶端](#客戶端) · [開發](#開發)

<a name="install-docker"></a>

## NAS 安裝

準備支援 Docker Compose 的 NAS，以及至少一個已存在的媒體資料夾。本指南使用 [v0.0.1](https://github.com/KoukeNeko/neko-cloud/releases/tag/v0.0.1)。GitHub Actions 發佈的公開映像支援 `linux/amd64`（x86-64）與 `linux/arm64`（AArch64）。請先確認 NAS 型號可以安裝表中的容器工具。

| 平台 | 安裝入口 | NAS 媒體路徑範例 |
| --- | --- | --- |
| [Synology 群暉](#synology) | DSM Container Manager → 專案 | `/volume1/photo` |
| [QNAP 威聯通](#qnap) | Container Station 3 → Applications | `/share/Multimedia` |
| [ASUSTOR 華芸](#asustor) | Portainer CE → Stacks | `/volume1/Media` |
| [TerraMaster 鐵威馬](#terramaster) | Docker Manager / Container Manager → Projects | `/Volume1/Media` |
| [UGREEN 綠聯](#ugreen) | UGOS Pro Docker → Project | `/volume1/Media` |
| [TrueNAS](#truenas) | Apps → Install via YAML | `/mnt/tank/media` |
| [Unraid](#unraid) | Compose Manager Plus → Compose | `/mnt/user/Media` |
| [OpenMediaVault](#openmediavault) | Services → Compose → Files | `/srv/dev-disk-by-uuid-…/Media` |
| [其他 NAS 或 Linux](#指令列安裝) | Docker Compose v2 | `/srv/media` |

路徑請換成 NAS 本機實際存在的絕對路徑。使用專門存放檔案的共享資料夾可縮小容器可以存取的範圍。上傳、裝置備份、移動和刪除都需要對相應資料夾有寫入權限。

### 圖形介面用的 Compose YAML

這是一份完整的 `docker-compose.yml`，可貼進 NAS 的 Compose 專案編輯器，也可[在終端機直接啟動](#指令列安裝)。範例會同時掛載 Synology 的 `/volume1/homes` 和 `/volume1/music`，這兩個掛載與資料庫設定都在同一個檔案。

1. 把兩處 `REPLACE_WITH_HEX_PASSWORD` 換成同一組隨機資料庫密碼。可在有 OpenSSL 的電腦執行 `openssl rand -hex 24`。用十六進位可直接放進資料庫連線網址。
2. 若你的 NAS 路徑不同，修改 `services.nekod.volumes` 裡冒號左邊的路徑。右邊是容器內的路徑，每個共享資料夾各占一行，掛到 `/media` 下不同的名稱。保留 `nekodata:/data`。
3. 如果 NAS 的 `8080` 已被占用，把 `8080:8080` 改成 `9080:8080`，之後用 `9080` 開啟網頁。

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
    image: ghcr.io/koukeneko/neko-cloud:0.0.1
    restart: unless-stopped
    depends_on:
      db:
        condition: service_healthy
    environment:
      NEKO_DATABASE_URL: "postgres://neko:REPLACE_WITH_HEX_PASSWORD@db:5432/neko"
    ports:
      - "8080:8080"
    volumes:
      - nekodata:/data
      - "/volume1/homes:/media/homes"
      - "/volume1/music:/media/music"

volumes:
  pgdata:
  nekodata:
```

### Synology

1. 在 DSM 的 **套件中心**安裝並開啟 **Container Manager**。在 File Station 準備一個專案目錄，例如 `docker/neko-cloud`。
2. 到 **專案 → 新增**，名稱填 `neko-cloud`，路徑選專案目錄。來源選擇建立 Compose 檔案，把[上面的 YAML](#圖形介面用的-compose-yaml)貼進編輯器。
3. 完成精靈並啟動專案。從區網[開啟網頁](#首次設定)，在設定精靈勾選 `homes` 和 `music` 即可加入這兩個資料夾。

`homes` 包含 NAS 上各帳號的家目錄。若只要加入某個人的檔案，把主機路徑改成 `/volume1/homes/帳號名稱` 即可。

操作介面見 [Synology Container Manager 專案文件](https://kb.synology.com/en-global/DSM/help/ContainerManager/docker_project)。

### QNAP

1. 在 QTS 或 QuTS hero 的 **App Center** 安裝並開啟 **Container Station 3**。
2. 到 **Applications → Create**，命名為 `neko-cloud`，貼上[上面的 YAML](#圖形介面用的-compose-yaml)。媒體可用 `/share/Multimedia` 這類共享路徑。若下方檔案在容器內看不到，請改用該共享資料夾在 NAS 上的實際路徑，可用 `readlink -f /share/Multimedia` 查詢。
3. 按 **Validate** 驗證後建立專案，等 `db` 和 `nekod` 啟動。QTS 常用 `8080` 作為管理埠，若有衝突就用前述 `9080:8080`。

操作介面見 [QNAP Container Station 3 指南](https://www.qnap.com/en-us/how-to/tutorial/article/how-to-use-container-station-3)。

### ASUSTOR

1. 在 ADM 的 **App Central** 安裝 **Docker Engine** 和 **Portainer CE**，開啟 Portainer 並完成初始登入。
2. 選擇 NAS 的本機 Docker 環境，到 **Stacks → Add stack → Web editor**。
3. 名稱填 `neko-cloud`，貼上[上面的 YAML](#圖形介面用的-compose-yaml)，確認共享資料夾所在的磁碟區後按 **Deploy the stack**。

套件與操作介面見 [ASUSTOR Portainer CE](https://www.asustor.com/en/app_central/app_detail?id=1188)及 [Portainer Stack 文件](https://docs.portainer.io/user/docker/stacks/add)。

### TerraMaster

1. 在 TOS **App Center** 安裝容器工具。TOS 6 使用 **Docker Manager**，TOS 7 使用 **Container Manager**。
2. 到 **Projects → Add**，名稱填 `neko-cloud`，選擇存放專案的資料夾，然後選 **Create YAML File**。
3. 貼上[上面的 YAML](#圖形介面用的-compose-yaml)，填入媒體資料夾的實際路徑，注意 `/Volume1` 的大小寫。驗證後按 **Apply**，再確認專案已啟動。

操作介面見 [TOS 6 Docker Manager](https://help.terra-master.com/docs/TOS6/application/docker-manager/)及 [TOS 7 Container Manager](https://help.terra-master.com/docs/TOS7/application/container-manager)。

### UGREEN

1. 在 UGOS Pro 的 **App Center** 安裝 **Docker**。在 **Files** 找到要掛載的共享資料夾，用 **Copy storage path** 取得本機路徑。
2. 開啟 **Docker → Project → Create**，命名為 `neko-cloud`。
3. 把[上面的 YAML](#圖形介面用的-compose-yaml)貼到 **Compose configuration**，填入複製的路徑後按 **Deploy**。在 **Container** 頁確認兩個服務都已啟動。

操作介面見 [UGOS Pro Compose 專案指南](https://support.ugnas.com/detail/article/en-US/411)及 [掛載路徑說明](https://support.ugnas.com/detail/article/en-US/487)。

### TrueNAS

1. 使用採用 Docker Apps 的 TrueNAS SCALE 24.10 或更新版本。在 **Apps** 選擇 Apps pool，並在 **Datasets** 確認媒體的實際路徑，例如 `/mnt/tank/media`。
2. 到 **Apps → Discover Apps**，從右上的更多選單開啟 **Install via YAML**。名稱填 `neko-cloud`，把[上面的 YAML](#圖形介面用的-compose-yaml)貼到 **Custom Config**，按 **Save**。
3. 確認應用程式狀態為 **Running**。若檔案看不到或上傳失敗，在 **Datasets** 檢查該媒體資料集的權限與 ACL，確認容器能讀取或寫入所需目錄。

操作介面見 [TrueNAS Custom App 文件](https://www.truenas.com/docs/scale/apps/installcustomappscreens/)。

### Unraid

1. 啟動陣列，並在 **Settings → Docker** 開啟 Docker。
2. 透過 **Apps**（Community Applications）安裝社群外掛 **Compose Manager Plus**，取得 Compose 和專案管理介面。
3. 到 **Docker → Compose → Add Stack**（也可能在頂部獨立的 **Compose** 頁籤），名稱填 `neko-cloud`。在編輯器貼上[上面的 YAML](#圖形介面用的-compose-yaml)，媒體路徑填 `/mnt/user/` 底下的實際共享資料夾，儲存後按 **Compose Up**。

操作介面見 [Unraid Compose Manager Plus](https://ca.unraid.net/apps/compose-manager-plus-0wft8je0ra0zhy)。

### OpenMediaVault

1. 安裝 [OMV-Extras](https://wiki.omv-extras.org/)，到 **System → OMV-Extras** 啟用 **Docker Repo**，再到 **System → Plugins** 安裝 `openmediavault-compose`。本流程以 OMV 7／8 的 Compose 外掛為準。
2. 在 **Services → Compose → Settings** 指定存放 Compose 專案檔的共享資料夾並套用。到 **Storage → Shared Folders** 確認媒體共享資料夾的絕對路徑。
3. 到 **Services → Compose → Files** 新增項目，名稱填 `neko-cloud`，貼上[上面的 YAML](#圖形介面用的-compose-yaml)並儲存。選取該項目，按 **Up** 啟動專案。

安裝與操作見 OMV-Extras 的 [OMV 7](https://wiki.omv-extras.org/doku.php?id=omv7:docker_in_omv)及 [OMV 8](https://wiki.omv-extras.org/doku.php?id=omv8:docker_in_omv)指南。

### 指令列安裝

在 NAS 的 SSH 終端機或 Linux 主機上操作。請在有 Docker 使用權限的帳號下執行，並先用 `docker compose version` 確認已安裝 Compose v2。

**單檔安裝**。將[完整 YAML](#圖形介面用的-compose-yaml)存成 `docker-compose.yml`，修改密碼和掛載路徑，在同一目錄執行以下指令。這個範例只需要這一個設定檔。

```sh
docker compose -f docker-compose.yml up -d
```

**使用專案的環境變數範本**。需要選用的服務 profiles 時，可使用含 `.env` 的標準設定。

1. 在 NAS 的持久儲存空間建立專案目錄，下載與伺服器版本相符的設定檔。

   ```sh
   mkdir -p neko-cloud
   cd neko-cloud
   release_url=https://raw.githubusercontent.com/KoukeNeko/neko-cloud/v0.0.1
   curl -fsSL "$release_url/docker-compose.yml" -o docker-compose.yml
   curl -fsSL "$release_url/.env.example" -o .env
   ```

2. 編輯同目錄的 `.env`。換掉下列範例中的資料庫密碼與媒體路徑，保留 `NEKO_VERSION=0.0.1` 以安裝本指南對應的版本。

   ```dotenv
   NEKO_DB_PASSWORD=REPLACE_WITH_HEX_PASSWORD
   NEKO_MEDIA=/srv/media
   NEKO_BIND=0.0.0.0:8080
   NEKO_VERSION=0.0.1
   ```

   `NEKO_MEDIA` 會掛到容器的 `/media`。設定精靈可選取其中的子資料夾，例如 `/srv/media/Photos` 會顯示為 `/media/Photos`。若要加入整個獨立共享資料夾，可把 `NEKO_MEDIA` 設成 `./media`、建立空的 `media` 目錄，再在同一份 YAML [新增一行掛載](#掛載多個資料夾)，把共享資料夾掛到 `/media/library`。

   `NEKO_BIND` 可改成 `0.0.0.0:9080` 以避開主機連接埠衝突，也可以指定 NAS 的區網 IP，例如 `192.168.1.10:8080`。

3. 驗證設定、拉取映像並啟動。

   ```sh
   docker compose config --quiet &&
     docker compose pull &&
     docker compose up -d --no-build
   docker compose ps
   ```

## 首次設定

等 `db` 和 `nekod` 啟動後，在同一個區網用瀏覽器開啟 `http://NAS-IP:8080`。把 `NAS-IP` 換成 NAS 的區網 IP，若有變更主機連接埠也一起替換。

1. **建立管理員帳號。** 若頁面要求設定安全碼，到 Docker 專案中查看 `nekod` 的啟動日誌，或執行 `docker compose logs nekod`，找 `first-run WAN setup token`。
2. **選擇要索引的資料夾。** 在 `/media` 下點名稱進入資料夾，用勾選框選取，再按加入。切換目錄時會保留選取項目。加入後，原檔仍在 NAS 原來的位置。
3. **連接客戶端。** 可以掃設定精靈提供的 QR Code 配對手機，或把瀏覽器的 NAS 位址填進客戶端。也可以直接用網頁瀏覽檔案與相片。

日後可用管理員帳號開啟 `/#/welcome`，回到設定精靈。

## 掛載多個資料夾

在[同一份 Compose YAML](#圖形介面用的-compose-yaml)的 `services.nekod.volumes` 底下，每個 NAS 資料夾各加一行。以 Synology 為例，`/volume1/homes:/media/homes` 和 `/volume1/music:/media/music` 分別對應設定精靈裡的 `homes` 和 `music`。若已有索引，新增掛載時請保留原有的容器路徑。

另一顆硬碟上的資料夾也能用同樣的方式掛載，例如 `"/mnt/disk2/photos:/media/disk2-photos:ro"`。最後的 `:ro` 代表唯讀，適合只索引的資料夾。

若有啟用 `worker`，也把相同的媒體掛載加到 `services.worker.volumes`。存檔並重新部署後，回到[設定精靈](#首次設定)加入新掛載的資料夾。

## 更新與維護

### 更新映像

先查看 [GitHub Releases](https://github.com/KoukeNeko/neko-cloud/releases)並備份資料，然後更新原本的 Compose 專案。沿用專案名稱及 `pgdata`、`nekodata` 資料卷，避免讓服務接到新的空資料庫。

- **單檔設定**：改 YAML 中 `nekod` 映像的版本標籤，例如從 `ghcr.io/koukeneko/neko-cloud:0.0.1` 換成發佈頁指定的版本。在 NAS 管理介面儲存並重新部署，或再執行一次單檔安裝的啟動指令。
- **使用 `.env` 的設定**：更新 `NEKO_VERSION`，執行 `docker compose pull && docker compose up -d --no-build`。若發佈說明要求更新 Compose 檔，沿用原專案目錄的環境設定與自訂掛載。

| GHCR 映像 | 用途 |
| --- | --- |
| `ghcr.io/koukeneko/neko-cloud:0.0.1` | 伺服器與內建網頁 |
| `ghcr.io/koukeneko/neko-cloud-ml:0.0.1` | 選用的內容搜尋與人物辨識 |

`latest` 由預設分支建置更新。若要在自己選定的時間升級，請固定使用發佈版本標籤。

### 備份

| 資料 | 內容與備份方式 |
| --- | --- |
| 掛載到 `/media` 的 NAS 資料夾 | 原檔、裝置備份和 `.neko-trash/`。用 NAS 原有的快照或備份流程保存。 |
| `pgdata` | 管理員與帳號、相簿、分享、人物及索引。定期匯出 PostgreSQL。 |
| 專案設定 | 保存 Compose YAML。若使用 `.env`，一併備份。設定含有資料庫密碼，請存放在只有管理員可存取的位置。 |
| `nekodata` 與 `mlmodels` | 縮圖、地名資料及選用的 ML 模型，可重新產生或下載。 |

在指令列專案目錄執行以下指令，將資料庫備份寫到 NAS 本機，再複製到備份位置。用圖形介面部署時，可在 NAS 的 SSH 終端機以 `docker exec <db 容器名稱> pg_dump -U neko -d neko` 匯出，將容器名稱換成管理介面中該專案的 `db` 容器名稱，同樣把輸出導向備份檔。

```sh
docker compose exec -T db pg_dump -U neko -d neko > "neko-db-$(date +%Y%m%d-%H%M%S).sql"
```

### 排錯

| 症狀 | 檢查方式 |
| --- | --- |
| 拉取映像失敗 | 確認 NAS 能連線到 `ghcr.io` 和 Docker Hub，並使用 amd64 或 arm64。`no matching manifest` 通常表示架構不符。 |
| 網頁連不上 | 檢查 `db` 是否健康、`nekod` 是否在執行、NAS 防火牆是否允許區網連入，以及瀏覽器用的連接埠是否和主機側的映射一致。 |
| `nekod` 啟動時回報資料庫登入失敗 | 查看兩個服務的日誌並核對資料庫密碼。已初始化的 `pgdata` 會沿用原先的密碼，單改 Compose 設定不會更新 PostgreSQL 帳號。 |
| 資料夾是空的或無法寫入 | 確認 bind mount 左側指向 NAS 上實際存在的路徑，再檢查共享資料夾或資料集的權限，以及掛載是否設為唯讀。 |

指令列可用 `docker compose ps` 和 `docker compose logs --tail=100 db nekod` 查看狀態。圖形介面可在原本的專案裡查看兩個容器的日誌。

### 選用服務

標準 [Compose 檔](docker-compose.yml)提供 `ml`（內容搜尋和人物辨識）、`worker`（同一專案的額外背景處理服務）及 `caddy`、`tailscale` 配置。ML 服務需要在 `.env` 加上 `NEKO_ML_URL=http://ml:3003`，再執行 `docker compose --profile ml up -d --no-build`。首次啟動會下載約 1 GB 的模型。

若要從外網使用，請透過 HTTPS 反向代理或 VPN 存取。使用 `caddy` 或 `tailscale` profile 時，從對應版本的完整原始碼套件取得 [deploy/](deploy/) 下的設定檔，並依 [Compose 檔的 profile 說明](docker-compose.yml)設定。

## 客戶端

| 平台 | 使用方式 |
| --- | --- |
| Web | 開啟 NAS 網址，即可使用內建網頁。 |
| Windows | 從 [GitHub Releases](https://github.com/KoukeNeko/neko-cloud/releases)下載並解壓 Windows ZIP，啟動 `neko-cloud.exe` 或 `neko-photos.exe`。 |
| Android | 從通過的 [CI](https://github.com/KoukeNeko/neko-cloud/actions/workflows/ci.yml)下載 `neko-cloud-android-debug` 產物，或[自行建置](docs/reference.md#android-app)。 |
| iOS、iPadOS、macOS | 目前由 Xcode [自行建置](docs/reference.md#apple-app-ios-ipados-macos)。 |

[裝置備份規則](docs/reference.md#backup-rules)說明備份路徑、日期分類、檔案命名及重複檔案的處理方式。

## 開發

伺服器使用 Go 和 PostgreSQL 17，網頁隨伺服器提供。API 契約與跨平台測試規則在 [shared/](shared/)。[專案參考文件](docs/reference.md)收錄目錄結構、各平台建置方式、客戶端功能、API 與 CI 測試。
