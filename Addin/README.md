# SheetSlim в Excel: установка для проверки

[English below](#sheetslim-in-excel-installing-it-for-testing)

Надстройка открывает в Excel панель, которая показывает здоровье открытой книги и по кнопке лечит её на месте: убирает отмеченные вами неиспользуемые имена, стили и пустые строки.

**Что важно знать до проб:**

- Панель **меняет открытую книгу**, поэтому её права – чтение и запись (`ReadWriteDocument`). Без вашей кнопки она ничего не убирает, сама книгу не сохраняет и не закрывает. Но если включено автосохранение, Excel сразу запишет изменения в облако.
- **Удаление стилей отменить нельзя**, и прежняя история отмены при этом пропадает. Сначала сохраните копию. Пробуйте на копиях, а не на рабочих книгах.
- Установка без сайта – **только для своих проб**. Ей нужны свой сервер и доверенный сертификат на каждом компьютере, новый каждые 30 дней. Другим людям её не раздавать: для них будет сайт после ревью безопасности.

**Состояние:** установка на Mac проверена на подставной папке, в живом Excel – ещё нет. Скрипты для Windows не запускались вообще. Самой панели пока нет: папку `dist/` создаст сборка (`build.mjs`), до неё сервер не запустится и кнопка ничего не покажет.

| Файл | Что это |
| --- | --- |
| `manifest.xml` | рабочее описание: адрес опубликованной панели |
| `manifest.dev.xml` | пробное описание «SheetSlim (dev)»: всегда `https://localhost:3000`. Свой `Id`, может стоять рядом с рабочим |
| `manifest.template.xml` | образец, из которого сделаны оба. Править его, а не их |
| `icons/` | значки, сделаны из значка приложения: `tools/make-icons.sh` |
| `office-allowlist.json` | что панель может спросить у Excel; новое имя – решение, а не формальность. Проверка: `Tools/check-addin.sh` |
| `tools/` | сервер, установка, проверки |
| `tools/d0/` | набор для пробы на Windows |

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

Нужен только Windows PowerShell 5.1, он есть в Windows. Прав администратора не нужно, ничего не скачивается.

| Скрипт | Что делает |
| --- | --- |
| `install-windows.ps1` | создаёт сертификат `localhost` в личном хранилище пользователя (30 дней, ключ не выгружается), кладёт рядом файл `sheetslim-localhost.cer` и записывает путь к описанию в `HKCU\Software\Microsoft\Office\16.0\WEF\Developer`. Посмотреть заранее: `-WhatIf` |
| `serve-windows.ps1` | отдаёт папку панели на `https://localhost:3000`, только этому компьютеру. Остановить – Q |
| `install-windows.ps1 -Remove` | убирает запись реестра, доверие, сертификат с ключом и файл `.cer`. Чужие записи и сертификаты не трогает |

1. `.\Addin\tools\install-windows.ps1`
2. **Доверенным сертификат делаете вы**: дважды щёлкнуть `sheetslim-localhost.cer` → «Установить сертификат» → «Текущий пользователь» → «Поместить все сертификаты в следующее хранилище» → «Доверенные корневые центры сертификации» → «Готово» → «Да».
3. `.\Addin\tools\serve-windows.ps1`, окно не закрывать.
4. Перезапустить Excel. Кнопка – на «Главной»; если её нет – «Надстройки» («Мои надстройки») → «Надстройки разработчика».

**Если Windows запрещает** скрипт, сертификат или надстройку, скрипты останавливаются и говорят об этом. Запрет не обходим: политику запуска скриптов ради панели не менять. В обычной Windows скрипты часто выключены (`Get-ExecutionPolicy` отвечает `Restricted`) – тогда решает владелец компьютера.

### Проба на Windows

`node Addin/tools/d0/pack.mjs --page ПАПКА --books ПАПКА --out ПАПКА` собирает `SheetSlim-D0.zip`: скрипты, страницу пробы, тестовые книги, шаги и инструкцию на страницу (`README.txt`). Обратно приходит один файл `D0-result.zip` с журналом и выгрузками; имена пользователя и компьютера, пути и имена других книг из него убраны.

Страница пробы – любая папка, где есть одно описание с адресом `https://localhost:3000/…`, `.html`, `.js`, `.css`, `.wasm` и `icons/`. С сервером она говорит так:

| Запрос | Что |
| --- | --- |
| `GET /next?book=ИМЯ` | следующая команда из `steps.txt` или пусто. Команды получает только книга из папки `books` |
| `POST /log` | строка JSON в журнал. Ответ на команду начинается с неё самой: `{"cmd":{…,"id":1002},…,"result":{…}}` |
| `POST /save?name=имя&ext=xlsx` | выгрузка (`xlsx` или `json`), имя – `a-z`, `0-9`, `-` |

## Если не работает

| Что видно | Что делать |
| --- | --- |
| Кнопки нет | Перезапустить Excel целиком (Cmd+Q). Посмотреть «Главная» → «Надстройки». Проверить, что файл `sheetslim-manifest*.xml` лежит в папке `wef` |
| Панель пустая или «не удалось загрузить» | Открыть адрес из описания в Safari. Не открывается – не запущен сервер. Предупреждение – сертификат не доверенный или истёк: сервер сам создаёт новый, доверие нужно дать снова |
| Видно старую версию | Очистить кэш. На Mac – ещё «Очистить веб-кэш» в меню панели |
| «Нет папки …Documents» | Открыть Excel один раз и повторить |
| Windows: «СТОП» в окне | Прислать текст. Ничего не обходить |
| Пропали и другие надстройки | Microsoft предупреждает, что так бывает, если удалять описания по одному. Очистить кэш полностью и поставить надстройки заново |

## Проверки без Excel

```
node --test Addin/tools/install.test.mjs Addin/tools/windows.test.mjs
```

Ничего не устанавливают. Первый: описания, значки, установка и удаление на подставной папке, сервер для Mac. Второй только читает скрипты Windows и собирает набор пробы: PowerShell он не запускает. Нужны Node, `bash`, `openssl`, `zip`.

---

# SheetSlim in Excel: installing it for testing

The add-in opens a panel in Excel that shows the health of the open workbook and, at the press of a button, heals it in place: removes the unused names, styles and empty rows you ticked.

**Before you try it:**

- The panel **changes the open workbook**, so its permission is to read and write (`ReadWriteDocument`). It removes nothing until you press the button, and never saves or closes the workbook itself. With AutoSave on, though, Excel writes the changes to the cloud at once.
- **Removing styles cannot be undone**, and the earlier undo history goes with it. Save a copy first. Try it on copies, not on workbooks you work with.
- Installing without a site is **only for your own trials**. It takes a server and a trusted certificate on every computer, a new one every 30 days. Do not hand it out: other people will get a site after the security review.

**State:** the Mac installation has been tested on a made-up folder, not in a live Excel yet. The Windows scripts have never been run. The panel itself is not here yet: the build (`build.mjs`) will make the `dist/` folder; until then the server does not start and the button has nothing to show.

| File | What it is |
| --- | --- |
| `manifest.xml` | the working manifest, with the address of the published panel |
| `manifest.dev.xml` | the manifest for testing, "SheetSlim (dev)", always `https://localhost:3000`. It has its own `Id` and can stand next to the working one |
| `manifest.template.xml` | the template of both. Edit this one, not them |
| `icons/` | made from the icon of the app by `tools/make-icons.sh` |
| `tools/` | the servers, the installers, the tests |
| `tools/d0/` | the kit of the trial on Windows |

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

Windows PowerShell 5.1 is enough, and Windows has it. No administrator, no downloads.

| Script | What it does |
| --- | --- |
| `install-windows.ps1` | makes a `localhost` certificate in the personal store of the user (30 days, the key cannot be exported), puts `sheetslim-localhost.cer` next to itself and writes the path of the manifest to `HKCU\Software\Microsoft\Office\16.0\WEF\Developer`. `-WhatIf` shows the steps first |
| `serve-windows.ps1` | serves the folder of the panel at `https://localhost:3000`, to this computer only. Q stops it |
| `install-windows.ps1 -Remove` | removes the registry value, the trust, the certificate with its key and the `.cer` file. Leaves the values and certificates of others alone |

1. `.\Addin\tools\install-windows.ps1`
2. **Trusting the certificate is up to you**: double-click `sheetslim-localhost.cer` → Install Certificate → Current User → Place all certificates in the following store → Trusted Root Certification Authorities → Finish → Yes.
3. `.\Addin\tools\serve-windows.ps1`, and keep the window open.
4. Restart Excel. The button is on the Home tab; if not, look in Add-ins (My Add-ins) → Developer Add-ins.

**If Windows forbids** the script, the certificate or the add-in, the scripts stop and say so. They do not get around it, and neither should you: do not change the execution policy for the panel. Scripts are often off in an ordinary Windows (`Get-ExecutionPolicy` says `Restricted`); then it is for the owner of the computer to decide.

### The trial on Windows

`node Addin/tools/d0/pack.mjs --page DIR --books DIR --out DIR` makes `SheetSlim-D0.zip`: the scripts, the trial page, test workbooks, the steps and a page of instructions in Russian (`README.txt`). One file comes back, `D0-result.zip`, with the journal and the exports; the names of the user and the computer, paths and names of other workbooks are taken out.

A trial page is any folder with one manifest that leads to `https://localhost:3000/…`, `.html`, `.js`, `.css`, `.wasm` files and `icons/`. It talks to the server like this:

| Request | What |
| --- | --- |
| `GET /next?book=NAME` | the next command from `steps.txt`, or nothing. Only a workbook from the `books` folder gets commands |
| `POST /log` | a line of JSON for the journal. The answer to a command starts with the command: `{"cmd":{…,"id":1002},…,"result":{…}}` |
| `POST /save?name=name&ext=xlsx` | an export (`xlsx` or `json`); the name is made of `a-z`, `0-9`, `-` |

## When it does not work

| What you see | What to do |
| --- | --- |
| No button | Quit Excel completely (Cmd+Q) and open it again. Look in Home → Add-ins. Check that `sheetslim-manifest*.xml` is in the `wef` folder |
| An empty panel or a loading error | Open the address from the manifest in Safari. It does not open: the server is not running. A warning: the certificate is not trusted or has expired. The server makes a new one by itself, and you have to trust it again |
| An old version | Clear the cache. On a Mac also use Clear Web Cache in the menu of the panel |
| "open Excel once first" | Open Excel once and try again |
| Windows: "STOPPED" in the window | Send the text. Do not get around it |
| Other add-ins are gone too | Microsoft warns that deleting manifests one by one can do that. Clear the cache completely and install the add-ins again |

## Tests without Excel

`node --test Addin/tools/install.test.mjs Addin/tools/windows.test.mjs` installs nothing. The first checks the manifests, the icons, installing and removing on a made-up folder, and the Mac server. The second only reads the Windows scripts and packs a trial kit; it does not run PowerShell. They need Node, `bash`, `openssl` and `zip`.
