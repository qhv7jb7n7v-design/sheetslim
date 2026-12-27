# SheetSlim в Excel: установка для проверки

[English below](#sheetslim-in-excel-installing-it-for-testing)

Надстройка открывает в Excel панель, которая показывает, что в книге лишнего и что стоит исправить. Права – только чтение (`ReadAllDocument`). Это установка вручную, для проверки, а не для раздачи пользователям.

**Состояние:** установка проверена на подставной папке, в живом Excel – ещё нет. Скрипт для Windows не запускался вообще. Самой панели пока нет: папку `dist/` создаст сборка (`build.mjs`), до неё сервер не запустится и кнопка ничего не покажет.

| Файл | Что это |
| --- | --- |
| `manifest.xml` | рабочее описание: адрес опубликованной панели |
| `manifest.dev.xml` | пробное описание «SheetSlim (dev)»: всегда `https://localhost:3000`. Свой `Id`, может стоять рядом с рабочим |
| `manifest.template.xml` | образец, из которого сделаны оба. Править его, а не их |
| `icons/` | значки, сделаны из значка приложения: `tools/make-icons.sh` |
| `tools/` | сервер, установка, проверки |

## Поменять адрес сайта

Адрес записан в одном месте: строка `SITE` в `tools/make-manifests.mjs` (сейчас `https://localhost:3000`, адрес ещё не выбран). После правки:

```
node Addin/tools/make-manifests.mjs
```

На сайте по этому адресу должны лежать `index.html` и папка `icons/`. Адрес записан внутри установленного описания: если он сменится, надстройку ставят заново. `Id` не менять никогда.

## Mac

Команды – из корня репозитория. Нужны Node и `openssl`.

1. **Сервер.** `node Addin/tools/serve.mjs` – отдаёт `Addin/dist` на `https://localhost:3000`, только этому Mac. Другая папка – `--root`. Окно не закрывать, остановить – Ctrl+C.
2. **Сертификат, один раз.** Сервер создаёт его в `~/Library/Application Support/SheetSlim-addin-dev/` на 30 дней. Доверенным его делаете вы: откройте `localhost-cert.pem` в «Связке ключей», «Доверие» → «Всегда доверять». Сертификат от пробной панели подойдёт, пока не истёк.
3. Проверка: `https://localhost:3000` открывается в Safari без предупреждения.
4. **Установка.** `Addin/tools/install-mac.sh --dev`. Скрипт напишет, какой файл и куда положил. Заранее посмотреть, ничего не записывая: добавить `--dry-run`. macOS может спросить, можно ли Терминалу обращаться к данным других программ.
5. Перезапустить Excel, открыть книгу. Кнопка SheetSlim – на вкладке «Главная»; если её нет – «Главная» → «Надстройки».

Рабочее описание ставится той же командой без `--dev`; сервер и сертификат ему не нужны, когда панель лежит на сайте. Проверить на другом адресе: `--url https://…`.

**Обновить.** Изменились только страницы – закрыть и открыть панель. Изменилось описание или значки – поставить ещё раз и перезапустить Excel; если видно старое, очистить кэш.

**Убрать.** `Addin/tools/install-mac.sh --remove`, перезапустить Excel. Скрипт удаляет только два своих файла и сверяет их `Id`; чужие надстройки не трогает. Потом, если больше не нужно: удалить сертификат `localhost` из «Связки ключей» и папку `SheetSlim-addin-dev`.

**Очистить кэш** ([инструкция Microsoft](https://learn.microsoft.com/en-us/office/dev/add-ins/testing/clear-cache)). Закрыть Office и удалить содержимое `~/Library/Containers/com.Microsoft.OsfWebHost/Data/`. Полная очистка по инструкции удаляет и содержимое `~/Library/Containers/com.microsoft.Excel/Data/Documents/wef` – вместе со **всеми** надстройками, поставленными вручную.

**Отладчик панели.** Включить: `defaults write com.microsoft.Excel OfficeWebAddinDeveloperExtras -bool true`, затем в панели правой кнопкой – «Проверить элемент». Выключить: `defaults delete com.microsoft.Excel OfficeWebAddinDeveloperExtras`.

## Windows (не проверено)

1. Скопировать на машину папку `Addin/`. Открыть PowerShell **от администратора** под тем же пользователем, под которым работает Excel: без этого не создать общую папку.
2. `.\Addin\tools\install-windows.ps1 -Url https://адрес-сайта`. Посмотреть заранее: `-WhatIf`. Скрипт создаёт `%LOCALAPPDATA%\SheetSlimAddin`, открывает её вам на чтение и добавляет один доверенный каталог Excel.
3. Перезапустить Excel: «Главная» → «Надстройки» → «Дополнительно» → «Общая папка» → SheetSlim → «Добавить».
4. Убрать: `.\Addin\tools\install-windows.ps1 -Remove`, закрыть Office, удалить содержимое `%LOCALAPPDATA%\Microsoft\Office\16.0\Wef\` (там кэш всех надстроек).

Скрипты запрещены – то же руками: положить `manifest.xml` в папку, открыть к ней доступ и добавить путь `\\компьютер\папка` в «Файл» → «Параметры» → «Центр управления безопасностью» → «Параметры центра управления безопасностью» → «Доверенные каталоги надстроек», отметить «Показывать в меню». Панель с локального сервера (`-Dev`) потребует на той же машине Node, `openssl` и доверия сертификату; проще сайт.

## Если не работает

| Что видно | Что делать |
| --- | --- |
| Кнопки нет | Перезапустить Excel целиком (Cmd+Q). Посмотреть «Главная» → «Надстройки». Проверить, что файл `sheetslim-manifest*.xml` лежит в папке `wef` |
| Панель пустая или «не удалось загрузить» | Открыть адрес из описания в Safari. Не открывается – не запущен сервер. Предупреждение – сертификат не доверенный или истёк: сервер сам создаёт новый, доверие нужно дать снова |
| Видно старую версию | Очистить кэш. На Mac – ещё «Очистить веб-кэш» в меню панели |
| «Нет папки …Documents» | Открыть Excel один раз и повторить |
| Пропали и другие надстройки | Microsoft предупреждает, что так бывает, если удалять описания по одному. Очистить кэш полностью и поставить надстройки заново |

## Проверки без Excel

```
node --test Addin/tools/install.test.mjs
```

Ничего не устанавливает: описания, значки, установка и удаление на подставной папке, сервер. Нужны Node, `bash`, `openssl`.

---

# SheetSlim in Excel: installing it for testing

The add-in opens a panel in Excel that shows what a workbook does not need and what is worth correcting. Its permission is read-only (`ReadAllDocument`). This is an installation by hand, for testing, not a way to give the add-in to users.

**State:** the installation has been tested on a made-up folder, not in a live Excel yet. The Windows script has never been run. The panel itself is not here yet: the build (`build.mjs`) will make the `dist/` folder; until then the server does not start and the button has nothing to show.

| File | What it is |
| --- | --- |
| `manifest.xml` | the working manifest, with the address of the published panel |
| `manifest.dev.xml` | the manifest for testing, "SheetSlim (dev)", always `https://localhost:3000`. It has its own `Id` and can stand next to the working one |
| `manifest.template.xml` | the template of both. Edit this one, not them |
| `icons/` | made from the icon of the app by `tools/make-icons.sh` |
| `tools/` | the server, the installers, the tests |

## Changing the address of the site

It is written in one place: the `SITE` line of `tools/make-manifests.mjs` (now `https://localhost:3000`, the address is not chosen yet). Then run `node Addin/tools/make-manifests.mjs`.

The site must have `index.html` and the `icons/` folder at that address. The address is inside the installed manifest: when it changes, the add-in has to be installed again. Never change the `Id`.

## Mac

Run the commands from the root of the repository. Node and `openssl` are needed.

1. **Server.** `node Addin/tools/serve.mjs` serves `Addin/dist` at `https://localhost:3000`, to this Mac only. `--root` takes another folder. Keep the window open; Ctrl+C stops it.
2. **Certificate, once.** The server makes one in `~/Library/Application Support/SheetSlim-addin-dev/` for 30 days. Trusting it is up to you: open `localhost-cert.pem` in Keychain Access, Trust → Always Trust.
3. Check that `https://localhost:3000` opens in Safari without a warning.
4. **Install.** `Addin/tools/install-mac.sh --dev`. The script says which file it put where. Add `--dry-run` to see that first without writing anything. macOS may ask whether Terminal may access data of other apps.
5. Restart Excel and open a workbook. The SheetSlim button is on the Home tab; if not, look in Home → Add-ins.

The same command without `--dev` installs the working manifest; it needs no server or certificate once the panel is on the site. `--url https://…` tries another address.

**Update.** If only the pages changed, close and open the panel. If the manifest or the icons changed, install again and restart Excel; if the old one is still there, clear the cache.

**Remove.** `Addin/tools/install-mac.sh --remove`, then restart Excel. The script removes only its own two files, after checking their `Id`, and leaves other add-ins alone. When you no longer need them, delete the `localhost` certificate from Keychain Access and the `SheetSlim-addin-dev` folder.

**Clear the cache** ([Microsoft's page](https://learn.microsoft.com/en-us/office/dev/add-ins/testing/clear-cache)). Quit Office and delete the contents of `~/Library/Containers/com.Microsoft.OsfWebHost/Data/`. The full procedure also deletes the contents of `~/Library/Containers/com.microsoft.Excel/Data/Documents/wef`, and with them **all** add-ins installed by hand.

**Debugger of the panel.** On: `defaults write com.microsoft.Excel OfficeWebAddinDeveloperExtras -bool true`, then right-click in the panel and choose Inspect Element. Off: `defaults delete com.microsoft.Excel OfficeWebAddinDeveloperExtras`.

## Windows (not tested)

1. Copy the `Addin/` folder to the machine. Open PowerShell **as administrator**, as the same user who runs Excel: a shared folder cannot be made without it.
2. `.\Addin\tools\install-windows.ps1 -Url https://address-of-the-site`. `-WhatIf` shows the steps first. The script makes `%LOCALAPPDATA%\SheetSlimAddin`, shares it with you for reading and adds one trusted catalog to Excel.
3. Restart Excel: Home → Add-ins → Advanced → Shared Folder → SheetSlim → Add.
4. Remove: `.\Addin\tools\install-windows.ps1 -Remove`, close Office, delete the contents of `%LOCALAPPDATA%\Microsoft\Office\16.0\Wef\` (the cache of all add-ins).

If scripts are not allowed, do the same by hand: put `manifest.xml` in a folder, share it and add `\\computer\folder` in File → Options → Trust Center → Trust Center Settings → Trusted Add-in Catalogs, with Show in Menu selected. A panel from a local server (`-Dev`) needs Node, `openssl` and a trusted certificate on that machine; the site is simpler.

## When it does not work

| What you see | What to do |
| --- | --- |
| No button | Quit Excel completely (Cmd+Q) and open it again. Look in Home → Add-ins. Check that `sheetslim-manifest*.xml` is in the `wef` folder |
| An empty panel or a loading error | Open the address from the manifest in Safari. It does not open: the server is not running. A warning: the certificate is not trusted or has expired. The server makes a new one by itself, and you have to trust it again |
| An old version | Clear the cache. On a Mac also use Clear Web Cache in the menu of the panel |
| "open Excel once first" | Open Excel once and try again |
| Other add-ins are gone too | Microsoft warns that deleting manifests one by one can do that. Clear the cache completely and install the add-ins again |

## Tests without Excel

`node --test Addin/tools/install.test.mjs` installs nothing. It checks the manifests, the icons, installing and removing on a made-up folder, and the server. It needs Node, `bash` and `openssl`.
