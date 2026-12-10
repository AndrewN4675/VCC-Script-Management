# VCC Standardized Patient File Management System

## Project summary

### One-sentence description of the project

The VCC Standardized Patient File Management System is a secure web application for organizing, searching, updating, and sharing standardized patient scripts and actor information.

### Additional information about the project

The Elson S. Floyd College of Medicine Virtual Clinical Center (VCC) uses simulations in which students interact with actors portraying patients in realistic clinical scenarios. Actors rely on scripts containing symptoms, medical history, emotional context, behavioral guidance, and door notes that prepare students for each encounter.

This project provides a centralized system for managing those scripts and related actor data. It combines a React frontend with a Go REST API, MongoDB document storage, and a SQLite actor database. The application includes script upload and versioning workflows, searchable data, authentication options, role-aware pages, and a local mock mode for frontend development.

## Installation

### Prerequisites

Install the following before starting:

- Git
- Docker Desktop with Docker Compose
- Node.js 24 or newer
- npm 9 or newer

Go 1.25.1 is required only when building or running the backend outside Docker. The normal installation uses the Go toolchain inside the Docker build.

### Add-ons

- **Docker Compose:** Builds and runs the Go backend and MongoDB together.
- **MongoDB:** Stores application documents, scripts, requests, and artifacts.
- **SQLite:** Stores actor information and ships with the included actor database.
- **Go REST API:** Provides backend authentication, document, request, artifact, and actor endpoints.
- **React, Vite, and Tailwind CSS:** Provide the frontend development and production UI.
- **JWT authentication:** Supports authenticated API requests and local login flows.
- **Local mock store:** Allows frontend work without a running backend when `VITE_USE_MOCK=true`.

### Installation Steps

1. Clone the repository and enter it:

   ```bash
   git clone https://github.com/AndrewN4675/VCC-Script-Management.git
   cd VCC-Script-Management
   ```

2. Start MongoDB and the backend from the repository root:

   ```bash
   docker compose --env-file .env -f Docker/docker-compose.yml up --build mongodb backend
   ```

   The backend refuses to start without `JWT_SECRET`. Copy `.env.example` to `.env` in the repository root and set `JWT_SECRET` (the file explains how to generate one); the other settings have development defaults. Keep `--env-file .env` in every `docker compose` command: Compose otherwise looks for `.env` next to the compose file (in `Docker/`), not in the repository root, and fails with "JWT_SECRET must be set". The backend is available at `http://localhost:8080`. The container initializes MongoDB and includes the SQLite actor database shipped in the repository; there is no separate seed command.

   Create your own admin account to log in with (once, with the backend running; choose your own name, email and an 8+ character password):

   ```bash
   docker compose --env-file .env -f Docker/docker-compose.yml exec -e ADMIN_NAME="Your Name" -e ADMIN_EMAIL=you@example.com -e ADMIN_PASSWORD="choose-a-password" backend ./seed-admin
   ```

   Accounts are kept in a Docker volume, so they survive restarts and rebuilds. To run the app for a team on a shared computer, see "Hosting for a team" below.

3. In a second terminal, install and start the active frontend:

   ```bash
   cd code/Frontend
   npm install
   ```

   Copy the example environment file to `.env.local`:

   ```bash
   # macOS/Linux
   cp .env.example .env.local

   # Windows PowerShell
   Copy-Item .env.example .env.local
   ```

   Start the Vite development server:

   ```bash
   npm run dev
   ```

4. Open `http://localhost:5173`.

   The Vite development server proxies `/api` requests to `http://localhost:8080`.

Run the Docker services and Vite frontend in separate terminals. Stop each process with `Ctrl+C` in its respective terminal.

#### Authentication and local development options

- Login uses email and password against the backend. Okta is disabled (see "Okta (disabled)" below).
- To run the frontend without the backend, set `VITE_USE_MOCK=true` in `.env.local`, then run `npm run dev`.
- The active frontend is `code/Frontend`. The root-level `Frontend` directory is legacy and should not be used for development.

## Hosting for a team

To let several people use the app, run it on one always-on computer (the "host"): a Linux server or a Windows PC. Everyone else only needs a web browser and a connection to the same network (the app is meant for the campus network, not the public internet).

Both kinds of host run the same app with the same data, so a backup made on one can be restored on the other. Only the helper scripts differ:

| | Linux server | Windows PC |
|---|---|---|
| Start, or restart after an update | `./start-host.sh` | `.\start-host.ps1` |
| Back up and restore | `./backup-host.sh` | `.\backup-host.ps1` |
| List the options | `./start-host.sh --help` | `Get-Help .\start-host.ps1 -Detailed` |

The options are the same, spelled `--app-url` on Linux and `-AppUrl` on Windows (`--admin-name`/`-AdminName`, `--no-migrate`/`-NoMigrate`, `--destination`/`-Destination`, and so on).

### One-time setup on a Linux server

1. Install Docker Engine with the Compose plugin, then let your own user run Docker and make it start when the server boots:

   ```bash
   sudo usermod -aG docker $USER
   sudo systemctl enable docker
   ```

   Then log out and back in (over SSH: type `exit`, then reconnect), so the first command takes effect. Check with `docker ps`, which should work without `sudo`. **Run the scripts as your normal user, never with `sudo`.**
2. Download the code into your home folder (install git first with `sudo apt install git` if `git` isn't found):

   ```bash
   cd ~
   git clone https://github.com/AndrewN4675/VCC-Script-Management.git
   cd VCC-Script-Management
   ```

   This folder is where everything below runs, and where `git pull` fetches updates later.
3. In the repository folder, run the script with the address people will type, and the first admin's name and email:

   ```bash
   ./start-host.sh --app-url http://SERVER-NAME:8080 --admin-name "Admin Name" --admin-email admin@example.edu
   ```

   Use the server's name, or its address from `hostname -I`, in place of `SERVER-NAME`. Set-password links are built from this address, so settle it before sending any links. The first run takes a few minutes. The script creates `.env` with random secrets, starts the app in the background and prints a one-time link for the admin. If it says "Permission denied", run `chmod +x start-host.sh backup-host.sh` once.
4. Open the printed link and choose a password. The link works once and expires after 48 hours.
5. From a second computer, open the address you gave `--app-url` and check you can log in. If it doesn't load and the server's `ufw` firewall is on, run `sudo ufw allow 8080/tcp`.

The app starts again by itself whenever Docker starts, including after a reboot, without anyone logging in.

### One-time setup on a Windows PC

1. Install Docker Desktop and set it to start when you sign in (Settings > General). Turn off sleep in Windows power settings, so the app stays reachable.
2. Open PowerShell in the repository folder and run:

   ```powershell
   .\start-host.ps1 -AppUrl http://VCC-DESKTOP:8080 -AdminName "Admin Name" -AdminEmail admin@example.edu
   ```

   If Windows says running scripts is disabled, use `powershell -ExecutionPolicy Bypass -File .\start-host.ps1` followed by the same options. The rest works as on Linux.
3. Open the printed link and choose a password.
4. From a second computer, open the same address. If it doesn't load, Windows Firewall is the usual cause; the script prints the one command that opens it (or run the script itself in an Administrator PowerShell).

### Upgrading a computer that ran an older version

Versions from before October 2026 stored their data in Docker volumes named after the folder the code was in. The first time you run the start script, it looks for that data and offers to copy it into this version: answer **Y**. It stops the older version's containers, copies its scripts and actors, and checks that the scripts can be read. The original volumes are only read, never changed, so the older data stays available if anything goes wrong.

- If it lists more than one older copy, type the name of the one to keep.
- If the older version's `.env` set `MONGO_USER` or `MONGO_PASSWORD`, put the same lines in this `.env` first. The script warns you if it can't read the copied scripts.
- To start empty instead, add `--no-migrate` (Windows: `-NoMigrate`).

Logins from the older version don't carry over (it didn't keep them), so create the admin with the admin name and email options as in the setup steps above.

### Day to day

Run these in the repository folder. The `docker compose` commands are the same on Linux and Windows.

- **Staying logged in:** a login lasts 8 hours and survives refreshing the page. It is kept for that browser tab only, so closing the tab, or opening a new one, means logging in again. Logging out ends it at once, and so does an admin resetting that person's password.
- **Approving someone:** they request access on the login page. An admin opens **Access Requests**, picks a role, clicks **Approve**, then copies the link shown and sends it to them (email or Teams). The link can't be shown again.
- **Forgotten password:** an admin clicks **Reset password** next to their name in the **Users** list and sends them the new link. This also logs them out.
- **If the only admin forgets their password:** on the host, run
  `docker compose --env-file .env -f Docker/docker-compose.yml exec -e ADMIN_RESET=true -e ADMIN_EMAIL=admin@example.edu backend ./seed-admin`
  and open the link it prints. Having two admins avoids this.
- **After an update:** `git pull`, then run the start script again. Your settings and data are kept.
- **Is it running, and what did it print:** `docker compose --env-file .env -f Docker/docker-compose.yml ps`, and the same with `logs backend --tail 50` in place of `ps`.
- **Stopping the app:** `docker compose --env-file .env -f Docker/docker-compose.yml down`. This keeps all data. **Never add `-v`**: it deletes every account and script.

### Backups

Accounts and actors live in a Docker volume on the host, and the scripts live in MongoDB, also on the host. If the host's disk fails, they are gone, so back them up.

- **Back up** (the app must be running): `./backup-host.sh` (Windows: `.\backup-host.ps1`). This saves a dated folder under `backups/` with the accounts, actors and scripts, and keeps the newest 14. Use `--destination` to save somewhere else, such as a network share, and `--keep 30` to keep more. **A backup on the same disk does not survive a disk failure**, so keep a copy on another machine. Backups contain password hashes: keep them private.
- **Restore:** `./backup-host.sh --restore backups/<folder>`. This replaces all current accounts and scripts with that backup, after saving the current state to a `before-restore_...` folder, which is never deleted automatically. It asks you to type `RESTORE` first (`--force` skips the question).
- **Every night automatically on Linux:** run `crontab -e` and add a line like this (change the paths):
  `0 2 * * * /home/you/VCC-Script-Management/backup-host.sh --destination /mnt/share/vcc-backups >> /home/you/vcc-backup.log 2>&1`
- **Every day automatically on Windows:** in Task Scheduler, or once from PowerShell (change the paths):
  `schtasks /Create /SC DAILY /ST 02:00 /TN "VCC backup" /TR "powershell -NoProfile -ExecutionPolicy Bypass -File C:\path\to\VCC-Script-Management\backup-host.ps1 -Destination E:\vcc-backups"`
  It only works while Docker Desktop is running and you are signed in.
- **Try a restore once** before relying on it, so you know it works.

## Functionality

After installation, the main workflow is:

1. Sign in with your email and password.
2. Use the dashboard to open the script library and search available standardized patient scripts.
3. Open a script to review its details, versions, medications, vitals, and related artifacts.
4. Create or submit a script request, then track its status from the request pages.
5. Authorized users can create, clone, update, publish, restore, and delete scripts.
6. Use the actor database to search for actors and manage actor records.

The frontend also supports mock mode, PDF generation, printing, and local development workflows backed by browser local storage.

Useful frontend commands, run from `code/Frontend`, include:

```bash
npm run build
npm run lint
npm run preview
```

## Okta (disabled)

Okta sign-in is turned off and removed from the active code. The Okta pieces are kept for reference:

- `code/Frontend/src/oktaConfig.js` is unused and left in place.
- The Okta variables in `Docker/docker-compose.yml` and `code/Frontend/.env.example` are commented out.
- The `@okta/*` npm packages and the Okta Go dependency are still installed.

The full working Okta version is at the git tag `okta-reference`. To restore it:

1. Inspect it with `git show okta-reference:code/Frontend/src/App.jsx` (or check out the tag in a separate worktree: `git worktree add ../vcc-okta okta-reference`).
2. Restore the Okta changes in `App.jsx`, `pages/Login.jsx`, `pages/Layout.jsx`, `components/RequireAuth.jsx` and `api/client.js`, for example `git checkout okta-reference -- <file>` for each, then reapply any auth changes made since.
3. Uncomment the Okta variables in `code/Frontend/.env.example` and copy them into `.env.local`.

## Known Problems

The frontend currently does not support all backend functionality, including some actor database features and permission workflows.

JWT authentication has been implemented but is still undergoing testing and validation.

Some UI elements require additional refinement and usability improvements.

These issues are planned to be addressed in upcoming sprints.

## Contributing

1. Fork it!
2. Create your feature branch: `git checkout -b my-new-feature`
3. Commit your changes: `git commit -am 'Add some feature'`
4. Push to the branch: `git push origin my-new-feature`
5. Submit a pull request :D

## Additional Documentation

- [Frontend documentation](code/Frontend/README.md)
- [Sprint 1 report](Sprints/Sprint_1/Sprint_Report/Sprint1_Report.md)
- [Sprint 1 demo video](Sprints/Sprint%201/Video/Sprint1_Demo.md)

## License

No license file has been added to the repository yet. Add a `LICENSE.txt` file with the project’s approved license before distributing the project.
