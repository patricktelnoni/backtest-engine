# Shared proxy settings for the API locations of deploy/docker/nginx.conf.
proxy_pass http://backtest_api;
proxy_http_version 1.1;
proxy_set_header Connection "";
proxy_set_header Host $host;
proxy_set_header X-Real-IP $remote_addr;
# $remote_addr (the real client after set_real_ip_from), never a client-sent X-Forwarded-For.
proxy_set_header X-Forwarded-For $remote_addr;
proxy_set_header X-Forwarded-Proto https;
