# NginxCaddyJail

## Описание

Защита Nginx и Caddy от перебора ресурсов, подозрительных HTTP-запросов и сканирования через Fail2Ban. Использует независимые ipset IPv4/IPv6 и правила RAW; файловое access-логирование Caddy включается автоматически.

Поддерживаемые системы: Debian/Ubuntu; root, systemd.

## Установка

```bash
sudo bash -c 's=$(curl -fsSL https://raw.githubusercontent.com/sngvy/NginxCaddyJail/main/NginxCaddyJail.sh) && [[ -n $s ]] && bash <(printf "%s\n" "$s")'
```

Для Caddy установщик настраивает JSON access-лог в `/etc/caddy/Caddyfile`. При применении изменённой конфигурации Caddy кратковременно останавливается и запускается заново.

## Настройка

- **Веб-серверы:** Nginx, Caddy или оба.
- **Область блокировки:** `all` — весь входящий и транзитный трафик IP; `web` — TCP/UDP 80 и 443; `custom` — до 15 TCP/UDP-портов через запятую.
- **IP клиента:** подтвердить использование прямого IP клиента.

## Удаление

```bash
sudo bash -c 's=$(curl -fsSL https://raw.githubusercontent.com/sngvy/NginxCaddyJail/main/NginxCaddyJail.sh) && [[ -n $s ]] && bash <(printf "%s\n" "$s") --uninstall'
```

Удаляются собственные jail, фильтры, правила RAW, ipset, службы и данные установщика. Настроенное access-логирование Caddy, файлы журналов и изменения прав доступа к сертификатам сохраняются; Fail2Ban и веб-серверы не удаляются.

## Файлы и службы

| Путь | Назначение |
|---|---|
| `/etc/nginxcaddyjail/config` | Конфигурация |
| `/etc/caddy/Caddyfile` | Конфигурация Caddy (настраивается access-логирование) |
| `/etc/systemd/system/fail2ban.service.d/90-nginxcaddyjail.conf` | Зависимости службы Fail2Ban |
| `/etc/fail2ban/jail.d/custom-rate-limit.conf` | Настройки jail |
| `/etc/fail2ban/filter.d/nginxcaddyjail-*.conf` | Фильтры HTTP-ошибок и сканеров |
| `/etc/fail2ban/action.d/nginxcaddyjail.conf` | Действия блокировки |
| `/usr/local/sbin/nginxcaddyjail-ctl` | Управление правилами и ipset |
| `/var/log/nginx/access.log` | Журнал запросов Nginx |
| `/var/log/caddy/access.log` | JSON-журнал запросов Caddy |

| Служба | Назначение |
|---|---|
| `nginxcaddyjail-sets.service` | Создание ipset до загрузки файрвола |
| `nginxcaddyjail-rules.service` | Проверка и восстановление RAW-правил |
| `nginxcaddyjail-rules.timer` | Проверка каждые 2 минуты |
| `fail2ban.service` | Анализ журналов и блокировка адресов |

## Диагностика

```bash
# Состояние jail
sudo fail2ban-client status

# Журнал запросов Nginx (если используется)
sudo tail -n 50 /var/log/nginx/access.log

# Журнал запросов Caddy (если используется)
sudo tail -n 50 /var/log/caddy/access.log

# Правила IPv4
sudo iptables -t raw -S NCJ-WEB-GUARD

# Правила IPv6
sudo ip6tables -t raw -S NCJ-WEB-GUARD

# Состояние таймера
systemctl list-timers nginxcaddyjail-rules.timer
```
