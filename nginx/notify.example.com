# Self-hosted OpenCode push relay. Ordinary HTTPS vhost on 203.0.113.11; the
# tunnel relay owns 203.0.113.10:443 and is never reached by this name.
#
# Certificate: the existing *.example.com lineage — notify is one label,
# so no separate certificate or ACME order is involved.
map $http_upgrade $connection_upgrade {
  default upgrade;
  '' close;
}

upstream notify_relay {
  server 10.0.0.10:30480 fail_timeout=0;
}

server {
  listen 203.0.113.11:443 ssl;
  http2 on;
  server_name notify.example.com;

  ssl_certificate     /etc/letsencrypt/live/example.com/fullchain.pem;
  ssl_certificate_key /etc/letsencrypt/live/example.com/privkey.pem;

  # Callback paths are bearer capabilities (sealed FCM token + ref). Never log them.
  access_log off;
  client_max_body_size 16k;
  proxy_read_timeout 15s;

  location / {
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto $scheme;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection $connection_upgrade;
    proxy_pass http://notify_relay;
  }
}
