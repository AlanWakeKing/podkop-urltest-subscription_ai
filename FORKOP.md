# Отдельный конвертер Xray JSON → Forkop

`forkop-converter.sh` — самостоятельный скрипт для Forkop 2.x. Он не меняет
`update.sh` для Podkop и **не обновляет** Forkop, sing-box или пакеты.
По умолчанию запускается только read-only проверка:

```sh
sh forkop-converter.sh --dry-run
```

Скрипт читает `SOURCE_1` и `SUBSCRIPTION_USER_AGENT` из установленного
`/etc/podkop-update.conf`, а существующий HWID — из `/etc/podkop-hwid`.
Временный ответ подписки и преобразованные URI хранятся в закрытом каталоге
под `/tmp`, который удаляется при завершении. URL и ключи не печатаются.
Для локальных тестов доступен `--input <file.json>` (без сетевого запроса).

Правила по исходному `remarks` профиля (до разбиения outbounds):

- `🇦🇱` → секция **Youtube**;
- `🇳🇱` → **AI**;
- `Germany #2/#5`, `Poland #1/#2` (с пробелом после `#` или без него),
  либо имена с `Finland`, `Sweden`, `Vena` → **Gemini**;
- `AUTO-EU` → **Other**;
- остальные профили не импортируются. Список для Gemini намеренно соответствует
  запросу пользователя и не расширяется догадками.

Каждый VLESS/TCP, VLESS/gRPC и Hysteria2 outbound создаёт самостоятельный
`connection_link`. XHTTP исключается: установленное на тестовой VM ядро Forkop
не заявляет его поддержку. Другие схемы, неподдерживаемые параметры и
неполные записи не импортируются; ошибки в поддерживаемых записях останавливают
применение до записи UCI. Балансировщики Xray `leastLoad`/`roundRobin` при
разбиении **не сохраняются**: Forkop использует существующие URLTest-группы.

`--apply` добавляет/обновляет только секции UCI `connection_link`, записанные
в приватном реестре `/etc/forkop-xray-backups/owned-ids`, и удаляет лишь
устаревшие записи из этого реестра. Чужой `fxj_` вызывает отказ без записи.
Скрипт сохраняет закрытую копию `/etc/config/forkop` в той же папке,
делает reload и сверяет наличие всех добавленных ссылок в живых URLTest-группах.
При ошибке или обычном сигнале завершения после записи пытается вернуть исходный
конфиг и сделать повторный reload. Внезапное отключение питания и принудительный
`SIGKILL` автоматический откат не запускают.
Нынешние подписки, пользовательские ссылки, URLTest-фильтры и маршруты остаются
без изменений. Повторный запуск без изменений не перезагружает сервис, но
проверяет живые URLTest-группы. Запрос подписки допускает только HTTPS и не
следует перенаправлениям, чтобы не передать HWID другому серверу.

Перед `--apply` на устройстве с важным трафиком нужен независимый доступ к
консоли и проверенный способ ручного восстановления; файл backup и
автоматическая попытка rollback сами по себе не доказывают восстановление.

Тесты: `for t in tests/test-forkop-*.sh; do sh "$t"; busybox ash "$t"; done`.

## Установка на отдельном Forkop-роутере

Нужны Forkop с уже созданными четырьмя секциями `Youtube`, `Gemini`, `AI`,
`Other` и по одной URLTest-группе в каждой; `jq`, `curl`, `flock`, `logger`,
`sha256sum`, `base64`, `uci`, `forkop`; собственные
`/etc/podkop-update.conf` (`SOURCE_1` + `SUBSCRIPTION_USER_AGENT`) и
`/etc/podkop-hwid`. **Не переносите HWID тестовой VM пользователю.**
Источник должен отвечать HTTPS 200 без редиректа. Перед установкой проверьте
доступ к консоли/резервное копирование и поддержку нужных протоколов ядром
именно этого роутера. Проверка x86_64 VM не заменяет проверку клиента.

Скачайте только три файла из **фиксированного коммита отдельной ветки**,
сверьте их SHA-256 с опубликованными для этого коммита значениями и установите
с правами root (значение `REF` — полный SHA коммита, не имя изменяемой ветки):

```sh
(
  set -eu
  REF='684c738d8bfe4a495a4bdb5c0808f14d9f41f27a'
  printf '%s\n' "$REF" | grep -Eq '^[0-9a-f]{40}$'
  BASE="https://raw.githubusercontent.com/AlanWakeKing/podkop-urltest-subscription_ai/$REF"
  mkdir -p /root/forkop-converter
  chmod 700 /root/forkop-converter
  for f in forkop-converter.sh forkop-xray.jq forkop-cron.sh; do
    curl -fSL --max-time 25 "$BASE/$f" -o "/root/forkop-converter/$f"
  done
  printf '%s  %s\n' \
    '63294d5824bcec8ed1fdbeebab0b01bb33e068cc9b02e8a0ae7f6d0e126c8d1c' /root/forkop-converter/forkop-converter.sh \
    '3c6c867b2fd2cc1f68196ade097231506baa2088bc63e5246259818e76afa688' /root/forkop-converter/forkop-xray.jq \
    '88621ad86b34178df2601e5b70c5a8105ece09b4f8393d889368bb1b4b28de98' /root/forkop-converter/forkop-cron.sh \
    | sha256sum -c -
  chmod 700 /root/forkop-converter/*.sh
  chmod 600 /root/forkop-converter/forkop-xray.jq
  sh /root/forkop-converter/forkop-converter.sh --dry-run
)
```

Если dry-run показывает ожидаемые серверы без ошибок, сохраните
`/etc/config/forkop` **в отдельной приватной копии** и запустите
`sh /root/forkop-converter/forkop-converter.sh --apply`. Скрипт сам создаёт
дополнительный backup перед каждой записью. После применения проверьте
`uci -X -q show forkop` (не пересылайте вывод: в нём есть URI с ключами),
URLTest-группы в Forkop и рабочее соединение Hysteria2/gRPC на этом роутере.
Исходные подписки не удаляются, поэтому старые и новые узлы сосуществуют.

Проверка новых подключений каждые шесть часов (в **локальном времени роутера**):

```sh
(
  set -eu
  LINE='17 */6 * * * /bin/sh /root/forkop-converter/forkop-cron.sh'
  CRON_COPY=$(mktemp /tmp/forkop-cron.XXXXXX)
  trap 'rm -f "$CRON_COPY"' EXIT
  [ ! -L /etc/crontabs/root ] || { echo 'root crontab is a symlink; stop' >&2; exit 1; }
  if [ -e /etc/crontabs/root ]; then
    crontab -l > "$CRON_COPY"  # Ошибка чтения = стоп, существующий cron не трогать.
  else
    # На новом OpenWrt crontab ещё не создан: это не ошибка чтения старого файла.
    [ -d /etc/crontabs ] && [ -w /etc/crontabs ] || exit 1
    : > "$CRON_COPY"
  fi
  if ! grep -Fqx "$LINE" "$CRON_COPY"; then
    printf '%s\n' "$LINE" >> "$CRON_COPY"
    crontab "$CRON_COPY"
    /etc/init.d/cron restart
  fi
  /etc/init.d/cron enable
)
/bin/sh /root/forkop-converter/forkop-cron.sh
logread -e forkop-converter
```

Cron запускает **`--apply --add-only`**: импортирует только новые ссылки, но
отказывается менять конфигурацию, если текущая подписка потеряла или изменила
хотя бы одну ранее импортированную ссылку. Удаления/смену учётных данных
обрабатывайте вручную через обычный `--apply` после проверки источника.
Reload происходит только при появлении новых ссылок. Общий lock исключает
одновременные применения. В syslog пишется лишь `updated`, `no_changes` или
код ошибки, без URI, HWID и URL подписки. При невалидном JSON/недоступном
источнике прежние подключения остаются на месте.
Для остановки автопроверки удалите **только** эту строку из crontab;
не отключайте cron целиком, если там есть другие задания. Здесь показана
инструкция для **ручной** установки на одном клиенте после отдельной проверки;
никакого массового включения на клиентских устройствах этот репозиторий не
производит. Не включайте cron на роутере без независимого доступа и
проверенного восстановления его собственной конфигурации.
