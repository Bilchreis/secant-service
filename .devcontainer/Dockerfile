FROM elixir:1.20.1-otp-29

RUN apt-get update && apt-get install -y curl git bash inotify-tools build-essential nodejs npm

ENV APP_HOME=/app
RUN mkdir -p $APP_HOME
WORKDIR $APP_HOME

RUN mix local.hex --force && \
    mix local.rebar --force
