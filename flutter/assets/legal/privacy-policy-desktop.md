# TEGNAL 데스크톱(Windows·Linux) 개인정보처리방침 / Privacy Policy

시행일 / Effective date: 2026-12-10

운영자 / Developer: **NextLine**

문의 / Contact: **contact@nextline.work** · https://nextline.work

이 방침은 Windows용 TEGNAL(Microsoft Store 및 설치 파일)과 Linux용 TEGNAL(Flathub의 Flatpak 및 설치 파일)에 적용됩니다. Android 앱과 Apple 앱에는 각각의 방침이 적용됩니다. English follows the Korean policy below.

## 컴퓨터의 라이브러리

저장 작품, 폴더, 작가, 태그, 메모, 사이트 주소, 검색 기록, 읽던 위치, 다운로드 기록과 설정을 컴퓨터의 앱 데이터 폴더에 보관합니다. TEGNAL 자체 계정이나 개발자 운영 라이브러리 서버는 없으며, 정상적인 라이브러리 이용으로 라이브러리 전체가 NextLine에 전송되지 않습니다. 앱은 광고, 행동 분석, 오류 보고 업로드 서비스를 사용하지 않습니다.

앱 데이터 폴더의 위치는 다음과 같습니다.

- Windows: `%APPDATA%\NextLine\TEGNAL`과 `%LOCALAPPDATA%\NextLine\TEGNAL`(캐시). Microsoft Store 버전은 Windows가 이 위치를 앱 패키지 안으로 옮겨 보관합니다.
- Linux(Flatpak): `~/.var/app/work.nextline.tegnal`
- Linux(그 밖의 설치): `~/.local/share/work.nextline.tegnal`과 `~/.cache/work.nextline.tegnal`

취향 통계와 리캡은 컴퓨터에서 저장·열람 활동과 작품 정보를 이용해 계산합니다. 리캡의 감상 시간을 위해 작품이 화면에 머문 시간과 본 페이지 수도 컴퓨터에만 기록합니다. 새 분석을 중단하거나 분석 기록을 초기화할 수 있습니다. 추천을 찾기 위한 태그 검색은 연결한 사이트로 전달됩니다. 챌린지 룰렛의 챌린지 정의, 진행 상황, 이미지 출처 선택도 컴퓨터에 저장합니다.

## 컴퓨터의 폴더

사용자가 연결한 만화·이미지 폴더는 그 자리에서 읽으며 앱 안으로 복사하지 않습니다. 폴더 위치는 이 컴퓨터의 설정에만 저장하고, 미리보기 이미지는 앱 캐시에 만듭니다. 연결한 폴더의 작품과 이미지는 Google Drive 동기화 대상이 아닙니다. Flatpak 버전은 사용자가 폴더 선택 창에서 고른 폴더와 기본 다운로드 폴더(`다운로드/TEGNAL`)에만 접근할 수 있습니다.

## 사이트 및 네트워크 요청

탐색, 검색, 작품 정보, 이미지, 영상 및 다운로드 요청은 사용자가 연결한 사이트와 해당 미디어 서버로 전달됩니다. 상대 서비스는 IP 주소, 요청 주소, 검색어, 작품 식별자, 사용자 에이전트 및 필요한 인증 정보·쿠키를 받을 수 있습니다. 외부 운영자의 개인정보처리방침이 적용되며 NextLine은 그들의 기록 보관·재이용·삭제를 통제하지 않습니다. 학습 모드에서 이미지 서버를 추가하지 않았다면 예시 그림은 Safebooru(safebooru.org)에서 불러옵니다.

데스크톱 앱에는 웹뷰(앱 안의 브라우저)가 없습니다. 브라우저 확인이나 로그인이 필요한 사이트는 사용자가 직접 브라우저에서 처리하며, 링크는 컴퓨터의 기본 브라우저로 엽니다.

앱이 관리하는 사이트 요청은 HTTPS를 사용하며 인증서 오류를 무시하지 않습니다. 백업 가져오기 성공 후에는 빠진 커버·제목·태그를 채우는 요청이 연결한 호환 사이트로 자동 전송되며, 상단 안내에서 일시정지할 수 있습니다. 커버와 이미지는 다시 이용할 수 있도록 컴퓨터에 캐시됩니다.

일부 네트워크는 접속하려는 서버 이름을 보고 연결을 중간에 끊습니다. "강력한 네트워크 보안"(기본값 켜짐)을 켜 두면, 이렇게 끊긴 요청을 앱 안의 우회 경로로 다시 보냅니다. 이 경로는 연결의 첫 메시지를 나누어 보내고, 서버 주소를 암호화된 DNS(DNS over HTTPS)로 찾습니다. 설정이 "자동"이면 Cloudflare(1.1.1.1)를 쓰며, 설정에서 Google(8.8.8.8)이나 Quad9(9.9.9.9)을 고르거나, 우회를 끈 상태에서 암호화된 DNS를 끌 수 있습니다. 고른 DNS 서비스는 조회한 서버 이름과 IP 주소를 받을 수 있습니다. 요청 자체는 사이트에 직접 전달되며 NextLine이나 다른 중계 서버를 거치지 않습니다. 이 경로가 필요했던 서버의 호스트 이름은 최대 7일 동안 컴퓨터에 기억합니다. 프록시는 `https_proxy`·`http_proxy` 환경 변수에 지정한 경우에만 사용합니다.

## 인증 정보

선택적으로 입력한 사이트 계정명·API 키, 사이트 로그인 쿠키(사용자가 브라우저에서 붙여 넣은 것), Google Drive 로그인 정보와 AI 채팅 기기 토큰은 다음 위치에 보관합니다.

- Windows: Windows 데이터 보호(DPAPI)로 현재 Windows 사용자에게 묶어 암호화한 파일(앱 데이터 폴더의 `flutter_secure_storage.dat`)
- Linux: 데스크톱의 키링(Secret Service, 예: GNOME 키링·KWallet). Flatpak에서는 데스크톱이 제공하는 Secret 포털을 쓸 수 있으며, 이 경우 포털이 준 키로 암호화한 파일이 앱 데이터에 저장됩니다.
- 키링이 없는 Linux: 키링이나 Secret 포털을 쓸 수 없는 경우, 앱 데이터 폴더의 `secrets.json` 파일에 **암호화하지 않고** 저장하며 파일 권한을 사용자 본인만 읽을 수 있게(600) 제한합니다. 디스크 암호화나 키링 설치를 권장합니다.

인증 정보는 해당 사이트 인증에 사용되며, 지원 방식에 따라 인증 헤더 또는 URL 질의 항목에 포함될 수 있습니다. 앱의 백업 파일과 Google Drive 동기화에는 비밀 인증 정보와 쿠키를 포함하지 않습니다. 사이트 계정 입력란을 비워 저장하면 앱에 저장된 인증 정보가 제거됩니다. 사이트 연결 제거는 연결을 보관 처리하며 저장 작품을 유지하므로, 외부 사이트의 계정과 기록 삭제는 해당 운영자에게 요청해야 합니다.

## Google Drive 동기화와 백업

Google 계정을 연결하면 라이브러리를 여러 기기(Android, iPhone·iPad·Mac, Windows, Linux)에서 같이 쓸 수 있습니다. 로그인은 컴퓨터의 기본 브라우저에서 Google 화면으로 진행하며, 앱은 비밀번호를 보거나 저장하지 않습니다. 앱이 요청하는 권한은 이메일 주소 확인(openid, email)과, 앱이 만든 파일에만 접근하는 Drive 권한(drive.file)입니다. 앱은 사용자의 다른 Drive 파일을 읽지 않습니다.

Drive의 `TEGNAL` 폴더에 다음을 저장합니다.

- 라이브러리 파일: 저장 작품, 폴더, 작가, 메모, 검색 기록과 저장한 검색, 이미지 모드의 서버·즐겨찾기·기록·챌린지, 학습 진행, 동영상 모드의 저장·기록·구독·검색, 일부 설정. 캐시, API 키, 쿠키, 이 컴퓨터의 화면 배치, 연결한 컴퓨터 폴더의 작품은 제외합니다.
- 취향 기록
- 자동 백업(`.tegnalbackup`): "Google 드라이브에 보관"은 기본으로 켜져 있으며 라이브러리 동기화와 별개로 끌 수 있습니다. 백업에는 미디어, 캐시, 인증 정보가 들어가지 않으며, 백업 파일 이름에는 컴퓨터 이름이 들어갑니다.

기기 구분을 위해 무작위로 만든 설치 식별자의 해시를 사용합니다. 이 데이터는 사용자의 Google Drive에 저장되고 NextLine 서버로 전송되지 않으며, [Google 개인정보처리방침](https://policies.google.com/privacy)이 적용됩니다. 연결 해제를 하면 컴퓨터의 로그인 정보를 지우고 Google에 권한 취소를 요청하며, Drive에 저장된 데이터는 남습니다. "모든 Google 드라이브 데이터 삭제"로 모든 기기의 동기화 데이터, 취향 기록, 백업을 Drive에서 지울 수 있습니다.

## AI 기능

AI 채팅과 설정 도우미는 NextLine의 채팅 서버(chat.nextline.work)를 거쳐 Anthropic의 Claude 모델로 답합니다. 처음 사용할 때 무작위로 만든 기기 식별자로 이 컴퓨터를 등록하고, 이후 요청에는 발급받은 토큰과 앱의 빌드 정보를 함께 보냅니다. 채팅에는 고른 챗봇, 언어, 입력한 이름(최대 40자), 대화 내용과 요약, 고른 모델 설정이 전송됩니다. 설정 도우미에는 설정 항목 목록과 현재 값, 대화 내용이 전송되며, 태그 목록은 개수만 보내고 태그 자체는 보내지 않습니다. 대화 기록은 컴퓨터에만 보관하며 백업과 동기화에 포함되지 않습니다. 채팅 서버는 요청을 처리하고 이용량을 관리하기 위해 이 정보를 사용하며, 답변 생성을 위해 Anthropic에 전달합니다.

학습 모드의 이미지 생성은 사용자가 입력한 Civitai API 키로 Civitai(civitai.com)에 직접 요청하며, Civitai의 개인정보처리방침이 적용됩니다.

데스크톱 앱은 이미지 번역 기능을 제공하지 않으며, 번역을 위해 이미지나 글자를 전송하지 않습니다.

## TEGNAL 파일 서버

앱은 공지, 추가 기능 목록, 상점 목록, 학습 자료, 구입한 코스·홈 장면, 챗봇 이미지를 NextLine의 파일 서버(addons.nextline.work)에서 내려받습니다. 공지는 앱을 열거나 다시 볼 때 최대 1시간에 한 번 확인합니다. 이 요청에는 IP 주소와 사용자 에이전트 외의 식별자가 포함되지 않습니다.

## 가져오기, 백업, 다운로드, 공유

사용자가 선택한 백업 파일(TEGNAL 백업, 챌린지 백업, Violet 북마크 백업, Anime Boxes 백업, 다른 만화 뷰어의 데이터베이스)을 컴퓨터에서 읽고, 요청한 경우 백업 파일을 내보냅니다. 연 파일은 읽는 동안 시스템 임시 폴더에 복사합니다. 가져온 다운로드 경로나 인증 헤더를 복사하지 않습니다. 자동 백업은 앱 데이터 폴더에도 보관합니다.

작품 다운로드는 기본으로 `다운로드/TEGNAL` 폴더(또는 사용자가 고른 폴더)에 저장되며, 앱을 삭제해도 남으므로 직접 삭제해야 합니다. 동영상 오프라인 저장은 앱 데이터 폴더에 보관합니다. 공유하면 글은 클립보드에 복사하고 이미지는 사용자가 고른 위치에 저장합니다.

데스크톱 앱에는 앱 잠금과 화면 캡처 차단 기능이 없습니다. 시크릿 모드는 사용할 수 있습니다.

## 보관 및 삭제

저장 작품과 메모·폴더 등은 사용자가 삭제하거나 앱 데이터를 지울 때까지 보관합니다. 검색 기록은 설정에서 저장 여부·보관 기간을 정하거나 삭제할 수 있습니다. 취향 분석 기록은 별도의 초기화 기능으로, 챌린지는 챌린지 목록에서 삭제할 수 있습니다.

컴퓨터에서 앱 데이터를 모두 지우려면 다음과 같이 합니다.

- Microsoft Store 버전: 앱을 제거하면 앱 데이터가 함께 삭제됩니다.
- Flatpak 버전: `flatpak uninstall --delete-data work.nextline.tegnal`
- 그 밖의 설치: 위에 적은 앱 데이터 폴더를 직접 삭제합니다.

Linux 키링에 저장된 항목("work.nextline.tegnal/FlutterSecureStorage"), 다운로드한 파일, 내보낸 파일, Google Drive 데이터와 외부 서비스 기록은 앱 제거 후에도 남을 수 있으므로 해당 위치의 관리 기능으로 별도 삭제하세요.

지원 문의를 보내면 발신 주소, 메시지와 선택한 첨부를 문의 처리·문제 조사에 사용합니다. 문의 정보나 AI 채팅 서버의 기록 삭제 요청은 **contact@nextline.work**로 보내세요. NextLine이 보유한 자료를 확인하여 삭제 요청을 처리하며, 법적 의무나 분쟁 대응에 필요한 경우에는 그 목적에 필요한 범위에서 보관할 수 있습니다. 비밀번호·API 키는 보내지 마세요.

방침이 변경되면 이 페이지의 시행일과 내용을 갱신합니다.

---

# English

This policy applies to **TEGNAL for Windows** (Microsoft Store and installer packages) and **TEGNAL for Linux** (the Flathub Flatpak and other packages), developed by **NextLine**. Contact: **contact@nextline.work**, https://nextline.work. Effective date: **December 10, 2026**. The Android and Apple apps have their own policies.

## Local library and statistics

Saved works, folders, artists, tags, notes, website addresses, search history, reading positions, download records and preferences are stored in the app's data folder on your computer. There is no TEGNAL account or developer-operated library server. Normal library use does not upload your library to NextLine. The app does not use advertising, behavioral analytics or crash-upload services.

The app's data folder is:

- Windows: `%APPDATA%\NextLine\TEGNAL` and `%LOCALAPPDATA%\NextLine\TEGNAL` (cache). For the Microsoft Store version, Windows keeps these inside the app package.
- Linux (Flatpak): `~/.var/app/work.nextline.tegnal`
- Linux (other packages): `~/.local/share/work.nextline.tegnal` and `~/.cache/work.nextline.tegnal`

Taste statistics and Recap are calculated locally from saved and opened works. For Recap, viewing time and pages viewed are also recorded on this computer only. You can stop new analysis or reset its records. Tag searches used to find recommendations are sent to your configured website. Challenge Roulette definitions, progress and image-source choices are also kept on this computer.

## Folders on your computer

Comics and image folders you connect are read where they are, not copied into the app. Their locations are kept in this computer's settings only, and thumbnails are cached by the app. Works and images from connected folders are not included in Google Drive sync. The Flatpak version can only access folders you choose in the folder picker and the default download folder (`Downloads/TEGNAL`).

## Websites and network requests

Browsing, search, metadata, media and download requests go to your configured websites and their media servers. Those services can receive your IP address, requested URLs, search terms, work identifiers, user agent and necessary authentication information or cookies. Their operators' policies apply; NextLine does not control their retention or deletion. If you haven't added an image server, learning mode loads its example pictures from Safebooru (safebooru.org).

The desktop app has no web view (in-app browser). Websites that need a browser check or sign-in are handled by you in your own browser, and links open in your default browser.

App-managed website requests use HTTPS and do not ignore certificate errors. After a successful backup import, the app automatically requests missing covers, titles and tags from your configured compatible source; you can pause this in the progress notice. Covers and images are cached on the computer.

Some networks cut connections based on the server name being contacted. With "Strong Network Security" on (the default), requests cut this way are retried through a route inside the app. It splits the connection's first message and looks the server up with encrypted DNS (DNS over HTTPS): Cloudflare (1.1.1.1) when set to Automatic, or Google (8.8.8.8) or Quad9 (9.9.9.9) if you choose one; with the route off you can also turn encrypted DNS off. The DNS service you use can receive the server names looked up and your IP address. Requests still go directly to the website, never through NextLine or another relay. The app remembers the host names of servers that needed this route on the computer for up to 7 days. A proxy is used only when set in the `https_proxy` or `http_proxy` environment variables.

## Credentials

Optional website usernames and API keys, website sign-in cookies (pasted by you from a browser), your Google Drive sign-in and the AI chat device token are kept:

- On Windows, in a file encrypted with Windows Data Protection (DPAPI) for the current Windows user (`flutter_secure_storage.dat` in the app's data folder).
- On Linux, in your desktop's keyring (Secret Service, such as GNOME Keyring or KWallet). In the Flatpak, the desktop's Secret portal may be used instead, which stores them in a file in the app's data, encrypted with a key the portal provides.
- On Linux without a keyring: if neither a keyring nor the Secret portal is available, they are stored **unencrypted** in `secrets.json` in the app's data folder, readable only by your user account (permissions 600). Disk encryption or a keyring is recommended.

Credentials are used to authenticate to that website and, depending on the supported API, may be sent in headers or URL query parameters. They are excluded from the app's backup files and from Google Drive sync. Clear a website's account fields to remove credentials stored by the app. Removing a connection archives it and keeps saved works; ask the website operator to delete its account or server records.

## Google Drive sync and backups

Connecting a Google account lets you use one library across devices (Android, iPhone, iPad and Mac, Windows, Linux). You sign in on Google's own page in your default browser; the app never sees or stores your password. The app asks to see your email address (openid, email) and for Drive access limited to files the app creates (drive.file). It does not read your other Drive files.

The app stores the following in a `TEGNAL` folder in your Drive:

- A library file: saved works, folders, artists, notes, search history and saved searches; image-mode servers, favorites, history and challenges; learning progress; video-mode saves, history, follows and searches; and some preferences. Caches, API keys, cookies, this computer's layout, and works from connected folders are excluded.
- Taste history.
- Automatic backups (`.tegnalbackup`). "Keep in Google Drive" is on by default and can be turned off separately from library sync. Backups contain no media, caches or credentials, and backup file names include the computer's name.

Devices are told apart by a hash of a randomly generated installation identifier. This data is stored in your Google Drive, not sent to NextLine's servers, and the [Google Privacy Policy](https://policies.google.com/privacy) applies. Disconnecting removes the sign-in from the computer and asks Google to revoke access; data already in Drive stays. "Delete All Google Drive Data" removes the synced library, taste history and backups of every device from Drive.

## AI features

AI chat and the Settings Assistant answer through NextLine's chat server (chat.nextline.work) using Anthropic's Claude models. On first use the computer registers with a randomly generated device identifier; later requests carry the token it receives and the app's build information. Chat requests include the bot you chose, your language, the name you entered (up to 40 characters), the conversation and its summary, and the model settings you chose. The Settings Assistant sends the list of settings, their current values and the conversation; for tag lists it sends only how many tags there are, never the tags. Conversations are kept on the computer only and are excluded from backups and sync. The chat server uses this information to answer and to manage usage, and passes it to Anthropic to generate answers.

Image generation in learning mode sends requests with your own Civitai API key directly to Civitai (civitai.com), whose privacy policy applies.

The desktop app has no image translation and sends no images or text for translation.

## TEGNAL file server

The app downloads notices, the add-on list, the shop list, learning materials, purchased courses and home scenes, and chatbot pictures from NextLine's file server (addons.nextline.work). Notices are checked when you open or return to the app, at most once an hour. These requests carry no identifier beyond your IP address and user agent.

## Files, backups, downloads and sharing

The app reads backup files you select (TEGNAL backups, challenge backups, Violet bookmark backups, Anime Boxes backups and another manga viewer's databases) on the computer and exports backup files when requested. Opened files are copied to the system's temporary folder while they are read. Download paths and authentication headers from those backups are not imported. Automatic backups are also kept in the app's data folder.

Downloaded works are saved to `Downloads/TEGNAL` (or a folder you choose) and remain after uninstalling until you delete them. Offline video saves are kept in the app's data folder. Sharing copies text to the clipboard and saves images where you choose.

The desktop app has no app lock or screen-capture blocking. Incognito Mode is available.

## Retention and deletion

Library data remains until you delete it or remove the app's data. Search-recording and retention settings, taste-history reset and challenge deletion are separate controls.

To remove all of the app's data from the computer:

- Microsoft Store version: uninstalling the app removes its data.
- Flatpak: `flatpak uninstall --delete-data work.nextline.tegnal`
- Other packages: delete the data folders listed above.

The Linux keyring item ("work.nextline.tegnal/FlutterSecureStorage"), downloaded and exported files, Google Drive data and third-party records may survive uninstallation and need separate deletion.

If you contact support, NextLine uses your sender address, message and chosen attachments to respond and investigate. Request deletion of support information or AI chat server records at **contact@nextline.work**. We review and process requests for information we hold, retaining information only where needed for applicable obligations or disputes. Do not send passwords or API keys. Changes to this policy will be published here with an updated effective date.
