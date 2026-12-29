ПАНЕЛЬ SHEETSLIM ДЛЯ EXCEL НА MAC: ПРОБНАЯ, УСТАНОВКА ВРУЧНУЮ               около 10 минут
(English: see below)

Панель показывает здоровье открытой книги и по кнопке убирает из неё отмеченное вами.

ДО УСТАНОВКИ
 - ПАНЕЛЬ МЕНЯЕТ ОТКРЫТУЮ КНИГУ. Удаление стилей отменить нельзя. Пробуйте на копиях,
   а не на рабочих книгах.
 - Наш код книгу никуда не отправляет. Нужны интернет (Excel берёт office.js у Microsoft)
   и Node (https://nodejs.org).
 - Сертификат – свой на каждом компьютере, на 30 дней: его создаёт сервер у вас. Ключ и
   сертификат никому не передавайте, чужие не ставьте. На другой Mac скачайте архив и там.
 - Компьютер рабочий или не ваш – сначала спросите его администратора или владельца.
 - Сверьте сумму:  shasum -a 256 SheetSlim-Panel-<версия>-macos.zip  и строка в SHA256SUMS
   на странице выпуска. Не совпала – не распаковывайте, скачайте заново.

1. ОТКРЫТЬ ПАПКУ В ТЕРМИНАЛЕ
   Распакуйте архив туда, где папка может остаться, например в «Документы».
   В Терминале наберите  cd  и пробел, перетащите в окно папку SheetSlim-Mac, нажмите Enter.
   Файлы не открывайте двойным щелчком: команды ниже набирают в Терминале целиком.

2. ЗАПУСТИТЬ СЕРВЕР
       node serve.mjs
   Окно не закрывайте, пока пользуетесь панелью. Остановить – Ctrl+C.
   Он виден только этому Mac и отдаёт только папку page.

3. ДОВЕРИТЬ СЕРТИФИКАТУ, раз в 30 дней
   Сервер написал путь к файлу localhost-cert.pem. Во втором окне Терминала:
       open -R ~/"Library/Application Support/SheetSlim-addin-dev/localhost-cert.pem"
   Файл откроется в Finder. Дважды щёлкните его, выберите связку «Вход». В «Связке ключей»
   дважды щёлкните localhost (в сведениях – организация SheetSlim) – «Доверие».
   В строке «Протокол SSL (Secure Sockets Layer)» выберите «Всегда доверять», остальные
   строки не трогайте. Закройте окошко и введите пароль Mac.
   Проверка: https://localhost:3000 открывается в Safari без предупреждения.
   Уже доверяли этому сертификату и предупреждения нет – пункт пропустите.

4. ПОСТАВИТЬ ПАНЕЛЬ, во втором окне, в той же папке (пункт 1)
       bash install-mac.sh
   Скрипт напишет, какой файл куда положил. На вопрос про данные других программ – «Разрешить»:
   описание панели ложится в папку Excel.
   Полностью закройте Excel (Cmd+Q) и откройте снова. Кнопка «SheetSlim (dev)» – на вкладке
   «Главная», а если её нет, «Главная» – «Надстройки».

В следующие дни нужен только пункт 2, из той же папки.

5. ОБНОВИТЬ
   Остановите сервер (Ctrl+C), закройте Excel (Cmd+Q). Удалите старую папку SheetSlim-Mac,
   распакуйте новый архив туда же и повторите пункты 1, 2 и 4. Сертификат лежит отдельно
   и остаётся прежним, пункт 3 не нужен.

6. НЕ РАБОТАЕТ
   Панель пустая – работает ли сервер и открывается ли адрес из пункта 3 в Safari.
   Перестала работать через месяц – сертификат истёк. Сервер при запуске создаст новый,
   удалите из «Связки ключей» старый localhost (организация SheetSlim) и повторите пункт 3.
   Видно старую панель – «Очистить веб-кэш» в меню панели.

7. УБРАТЬ
       bash install-mac.sh --remove
   Перезапустите Excel, остановите сервер. В «Связке ключей» удалите все
   сертификаты localhost с организацией SheetSlim, по одному за каждые 30 дней.
   Удалите папку SheetSlim-Mac и папку сертификата:
       rm -r ~/"Library/Application Support/SheetSlim-addin-dev"

LICENSE – лицензия SheetSlim, NOTICE – чужие части и их лицензии.


==========================================================================================
SHEETSLIM PANEL FOR EXCEL ON A MAC: A TRIAL, INSTALLED BY HAND               about 10 minutes

The panel shows the health of the open workbook and, at the press of a button, removes what
you ticked.

BEFORE YOU INSTALL
 - THE PANEL CHANGES THE OPEN WORKBOOK. Removing styles cannot be undone. Try it on copies,
   not on workbooks you work with.
 - Our code sends the workbook nowhere. You need the internet (Excel takes office.js from
   Microsoft) and Node (https://nodejs.org).
 - The certificate is separate on every computer and good for 30 days: the server makes it on
   yours. Do not give the key and the certificate to anyone, and do not install someone else's.
   For another Mac, download the archive there too.
 - If it is a work computer or not yours, ask its administrator or owner first.
 - Compare the checksum:  shasum -a 256 SheetSlim-Panel-<version>-macos.zip  with the line in
   SHA256SUMS on the release page. If it differs, do not unpack; download it again.

1. OPEN THE FOLDER IN TERMINAL
   Unpack the archive where the folder can stay, for example in Documents.
   In Terminal type  cd  and a space, drag the folder SheetSlim-Mac into the window, press Enter.
   Do not double-click the files: type the commands below in Terminal as they are.

2. START THE SERVER
       node serve.mjs
   Keep the window open while you use the panel. Ctrl+C stops it.
   Only this Mac can see it, and it serves only the folder page.

3. TRUST THE CERTIFICATE, once every 30 days
   The server printed the path of localhost-cert.pem. In a second Terminal window:
       open -R ~/"Library/Application Support/SheetSlim-addin-dev/localhost-cert.pem"
   The file is shown in Finder. Double-click it and choose the login keychain. In Keychain
   Access double-click localhost (organization SheetSlim), then Trust.
   Set Secure Sockets Layer (SSL) to Always Trust and leave the other lines alone.
   Close the window and enter the password of the Mac.
   To check: https://localhost:3000 opens in Safari without a warning.
   If you trusted this certificate before and there is no warning, skip this step.

4. INSTALL THE PANEL, in the second window, in the same folder (step 1)
       bash install-mac.sh
   The script says which file it put where. If macOS asks about data of other apps, allow it:
   the manifest of the panel goes into the folder of Excel.
   Quit Excel (Cmd+Q) and open it again. The "SheetSlim (dev)" button is on the Home tab;
   if not, look in Home - Add-ins.

On the following days only step 2 is needed, from the same folder.

5. UPDATE
   Stop the server (Ctrl+C), quit Excel (Cmd+Q). Delete the old folder SheetSlim-Mac, unpack
   the new archive in the same place and repeat steps 1, 2 and 4. The certificate lies
   elsewhere and stays, so step 3 is not needed.

6. IT DOES NOT WORK
   The panel is empty: is the server running, does the address of step 3 open in Safari?
   It stopped working after a month: the certificate has expired. The server makes a new one
   when it starts; delete the old localhost (organization SheetSlim) from Keychain Access and
   repeat step 3.
   You see the old panel: Clear Web Cache in the menu of the panel.

7. REMOVE
       bash install-mac.sh --remove
   Restart Excel, stop the server. In Keychain Access delete all localhost certificates of the
   organization SheetSlim, one for every 30 days.
   Delete the folder SheetSlim-Mac and the folder of the certificate:
       rm -r ~/"Library/Application Support/SheetSlim-addin-dev"

LICENSE is the license of SheetSlim, NOTICE lists the parts made by others and their licenses.
