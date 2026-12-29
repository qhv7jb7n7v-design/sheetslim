ПАНЕЛЬ SHEETSLIM ДЛЯ EXCEL В WINDOWS: ПРОБНАЯ, УСТАНОВКА ВРУЧНУЮ           около 10 минут
(English: see below)

Панель показывает здоровье открытой книги и по кнопке убирает из неё отмеченное вами.

ДО УСТАНОВКИ
 - ПАНЕЛЬ МЕНЯЕТ ОТКРЫТУЮ КНИГУ. Удаление стилей отменить нельзя, а в Excel 2021 Ctrl+Z
   не отменяет ничего из сделанного панелью. Пробуйте на копиях, а не на рабочих книгах.
 - Наш код книгу никуда не отправляет. Нужен интернет: Excel берёт office.js у Microsoft.
 - Сертификат – свой на каждом компьютере, на 30 дней: его создаёт установка у вас. Ключ и
   сертификат никому не передавайте, чужие не ставьте. На другой компьютер скачайте архив
   и там.
 - СКАЧАННЫЕ СКРИПТЫ WINDOWS ЧАСТО НЕ ЗАПУСКАЕТ: их запуск выключен (политика Restricted)
   или на файле стоит отметка «из интернета». Разрешать ли их, решает владелец компьютера,
   а на рабочем или чужом компьютере – его администратор. Не разрешено – панель на этот
   компьютер не ставится. Запрет не обходите и настройки безопасности ради панели не меняйте.
 - Права администратора скриптам не нужны.
 - Ещё не проверено: установка из этого архива и удаление в нынешнем виде.

ПОСТАВИТЬ

1. СВЕРИТЬ И РАСПАКОВАТЬ
   В PowerShell:  Get-FileHash SheetSlim-Panel-<версия>-windows.zip  и строка в SHA256SUMS
   на странице выпуска. Не совпала – не распаковывайте, скачайте заново.
   Правый щелчок по архиву – «Свойства». Если там есть галочка «Разблокировать», компьютер
   ваш и сумма совпала, поставьте её, ОК.
   В строке адреса Проводника наберите  %LOCALAPPDATA%  и распакуйте туда.
   Папка должна остаться на месте, пока вы пользуетесь панелью.

2. ОТКРЫТЬ POWERSHELL
   Откройте папку SheetSlim-Windows, в строке адреса наберите  powershell , нажмите Enter.
       Get-ExecutionPolicy
   Ответ RemoteSigned или Unrestricted – дальше. Другой ответ – остановитесь: скрипты
   на этом компьютере не разрешены.

3. ПОДКЛЮЧИТЬ
       .\install-windows.ps1

4. ДОВЕРИТЬ СЕРТИФИКАТУ, раз в 30 дней
   Он только для этого компьютера и вашей учётной записи, ключ из Windows не выгружается.
   Дважды щёлкните sheetslim-localhost.cer в этой папке:
   «Установить сертификат» – «Текущий пользователь» – «Далее» –
   «Поместить все сертификаты в следующее хранилище» – «Обзор» –
   «Доверенные корневые центры сертификации» – ОК – «Далее» – «Готово» – «Да».

5. ЗАПУСТИТЬ
       .\serve-windows.ps1
   Окно не закрывайте, пока пользуетесь панелью, и внутри него не щёлкайте. Остановить – Q.
   Полностью закройте Excel и откройте снова. В первый раз кнопки на «Главной» нет:
   «Вставка» – «Надстройки» – СТРЕЛКА рядом с «Мои надстройки» –
   «Надстройки для разработчиков» – «SheetSlim (dev)».

В следующие дни нужен только пункт 5: окно PowerShell в этой папке и .\serve-windows.ps1

ОБНОВИТЬ
   Остановите сервер (Q), закройте Excel. Удалите старую папку SheetSlim-Windows,
   распакуйте новый архив туда же (пункт 1) и повторите пункты 3 и 5. Сертификату уже
   доверяете – пункт 4 не нужен. Старая панель осталась – очистите кэш, см. ниже.

НЕ РАБОТАЕТ
   Скрипт не запускается, пишет «СТОП» или Windows отвечает «запрещено» – остановитесь.
   Непонятно – напишите нам: https://github.com/qhv7jb7n7v-design/sheetslim/issues
   Панель пустая – запущен ли сервер.
   Сервер пишет «Нет сертификата» или «ещё не доверенный», обычно через месяц –
   повторите пункты 3 и 4. Старые сертификаты уберёт удаление, см. ниже.

УБРАТЬ
   Остановите сервер (Q), закройте Excel, потом в той же папке:
       .\install-windows.ps1 -Remove
   Windows спросит, удалить ли сертификат, – «Да». Должно появиться «Готово».
   Удалите папку SheetSlim-Windows.
   Проверить: certmgr.msc – «Промежуточные центры сертификации» – «Сертификаты». Остался
   localhost, в сведениях которого «SheetSlim local panel», – удалите его вручную.
   Что остаётся: код панели в кэше Office и одна отметка «очистка не закончена», если её
   прервали. Книг и имён книг там нет.

ОЧИСТИТЬ КЭШ, если кнопка или старая панель остались
   Excel: «Файл» – «Параметры» – «Центр управления безопасностью» – «Параметры центра
   управления безопасностью» – «Доверенные каталоги надстроек». Отметьте очистку кэша
   веб-надстроек при следующем запуске, ОК, перезапустите Excel. Очистится кэш всех
   веб-надстроек Office; сами надстройки останутся.

LICENSE – лицензия SheetSlim, NOTICE – чужие части и их лицензии; открываются Блокнотом.


==========================================================================================
SHEETSLIM PANEL FOR EXCEL ON WINDOWS: A TRIAL, INSTALLED BY HAND             about 10 minutes

The panel shows the health of the open workbook and, at the press of a button, removes what
you ticked. The names of menus below are translated from a Russian Windows and Excel.

BEFORE YOU INSTALL
 - THE PANEL CHANGES THE OPEN WORKBOOK. Removing styles cannot be undone, and in Excel 2021
   Ctrl+Z undoes nothing of what the panel did. Try it on copies, not on workbooks you work
   with.
 - Our code sends the workbook nowhere. You need the internet: Excel takes office.js from
   Microsoft.
 - The certificate is separate on every computer and good for 30 days: the installation makes
   it on yours. Do not give the key and the certificate to anyone, and do not install someone
   else's. For another computer, download the archive there too.
 - WINDOWS OFTEN DOES NOT RUN DOWNLOADED SCRIPTS: scripts are turned off (the policy is
   Restricted) or the file is marked as coming from the internet. Whether to allow them is for
   the owner of the computer to decide, and on a work computer or someone else's, for its
   administrator. If they are not allowed, the panel cannot be installed on this computer.
   Do not get around the ban, and do not change security settings for the panel.
 - The scripts need no administrator rights.
 - Not checked yet: installing from this archive, and the removal as it is now.

INSTALL

1. CHECK AND UNPACK
   In PowerShell:  Get-FileHash SheetSlim-Panel-<version>-windows.zip  and the line in
   SHA256SUMS on the release page. If it differs, do not unpack; download it again.
   Right-click the archive - Properties. If there is an Unblock box, the computer is yours and
   the checksum matched, tick it, OK.
   Type  %LOCALAPPDATA%  in the address bar of File Explorer and unpack there.
   The folder has to stay in place while you use the panel.

2. OPEN POWERSHELL
   Open the folder SheetSlim-Windows, type  powershell  in the address bar, press Enter.
       Get-ExecutionPolicy
   RemoteSigned or Unrestricted: go on. Any other answer: stop, scripts are not allowed on
   this computer.

3. CONNECT
       .\install-windows.ps1

4. TRUST THE CERTIFICATE, once every 30 days
   It is only for this computer and your account, and its key cannot be exported from Windows.
   Double-click sheetslim-localhost.cer in this folder:
   Install Certificate - Current User - Next -
   Place all certificates in the following store - Browse -
   Trusted Root Certification Authorities - OK - Next - Finish - Yes.

5. START
       .\serve-windows.ps1
   Keep the window open while you use the panel, and do not click inside it. Q stops it.
   Close Excel completely and open it again. The first time there is no button on the Home tab:
   Insert - Add-ins - the ARROW next to My Add-ins - Developer Add-ins - "SheetSlim (dev)".

On the following days only step 5 is needed: PowerShell in this folder and .\serve-windows.ps1

UPDATE
   Stop the server (Q), close Excel. Delete the old folder SheetSlim-Windows, unpack the new
   archive in the same place (step 1) and repeat steps 3 and 5. You trust the certificate
   already, so step 4 is not needed. If the old panel is still there, clear the cache, see below.

IT DOES NOT WORK
   A script does not start or says STOPPED, or Windows says it is forbidden: stop.
   If it is not clear, write to us: https://github.com/qhv7jb7n7v-design/sheetslim/issues
   The panel is empty: is the server running?
   The server says there is no certificate or it is not trusted yet, usually after a month:
   repeat steps 3 and 4. The removal takes the old certificates away, see below.

REMOVE
   Stop the server (Q), close Excel, then in the same folder:
       .\install-windows.ps1 -Remove
   Windows asks whether to delete the certificate: Yes. Wait for the message that it is done.
   Delete the folder SheetSlim-Windows.
   To check: certmgr.msc - Intermediate Certification Authorities - Certificates. If a localhost
   with "SheetSlim local panel" in its details is still there, delete it by hand.
   What stays: the code of the panel in the cache of Office and one mark "clean-up not
   finished", if it was interrupted. No workbooks and no names of workbooks are there.

CLEAR THE CACHE, if the button or the old panel is still there
   Excel: File - Options - Trust Center - Trust Center Settings - Trusted Add-in Catalogs.
   Tick clearing the web add-in cache at the next start, OK, restart Excel. This clears the
   cache of all web add-ins of Office; the add-ins themselves stay.

LICENSE is the license of SheetSlim, NOTICE lists the parts made by others and their licenses;
both open in Notepad.
