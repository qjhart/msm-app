FROM postgres:18-bookworm
LABEL org.opencontainers.image.authors="Quinn Hart <qjhart@gmail.com>"

RUN apt-get update \
	&& apt-get install -y build-essential git-core \
    postgresql-server-dev-$PG_MAJOR \
    postgresql-contrib-$PG_MAJOR \
  curl less \
#  libv8-dev postgresql-$PG_MAJOR-plv8 \
  && rm -rf /var/lib/apt/lists/*


# I'm leaving this here for now, because it's a good test of the pig package manager.
# https://pig.pgsty.com/download/#packages
RUN  curl -fLO https://github.com/pgsty/pig/releases/download/v1.8.0/pig_1.8.0-1_amd64.deb && dpkg -i pig_1.8.0-1_amd64.deb && pig repo set && pig ext add uri -y && pig ext add age -y 

# Put at end to stop remaking everytime :)
COPY initdb.d/ /docker-entrypoint-initdb.d/

