#! /usr/bin/make -f

ignore:=initdb.d/README.org
org:=$(wildcard initdb.d/*.org)

sql:=$(patsubst %.org,%.sql,$(filter-out ${ignore},${org}))

name:=localhost/msm-app/db
tag:=dirty


.PHONY: help data

help:  ## Show this help message.
	@awk 'BEGIN {FS = ":.*## "}; /^[a-zA-Z0-9_-]+:.*## / {printf "\033[36m%-20s\033[0m %s\n", $$1, $$2}' ${MAKEFILE_LIST}

data:
#data: initdb.d/via_oai_dc.xmll initdb.d/via_api.xmll ## Generate XMLL files from Axiell Downloads

#initdb.d/via_oai_dc.xmll:
#	./oai_download.sh;\
#	mv via_oai_dc.xml initdb.d/via_oai_dc.xmll

#initdb.d/via_api.xmll:
#	./api_download.sh;\
#	mv via_api.xml initdb.d/via_api.xmll

build: data tangle ## Build Docker image with the tangled SQL files.
	docker buildx build -t ${name}:${tag} .


.PHONY:tangle
tangle:: ## Convert org-mode tangled files to their corresponding *.sql files.
tangle::${sql}

${sql}:%.sql:%.org ## Tangle %.org to %.sql
	emacs -Q --batch --eval "(progn (require 'ob-tangle)\
	    (dolist (file command-line-args-left)\
	      (with-current-buffer (find-file-noselect file)\
	        (org-babel-tangle))))" "$<"

.PHONY: clean
clean:  ## Remove all tangled SQL files, and the Docker image.
	rm -f ${sql}
	docker rmi ${name}:${tag} || true

.PHONY: server-net
server-net: ## Run a PostgreSQL container on a docker network 'msmnet'.
	docker run --rm -d --name msm -e POSTGRES_PASSWORD=msm ${name}:${tag}
	docker network create msmnet
	docker network connect msmnet msm

.PHONY: server
server: ## Run a PostgreSQL container on localhost port 5432.
	docker run --rm -p 5432:5432 -d --name msm -e POSTGRES_PASSWORD=msm ${name}:${tag}

.PHONY: stop
stop:  ## Stop the PostgreSQL container.
	docker stop msm || true

.PHONY: psql
psql:  ## Connect to the PostgreSQL container using psql.
	 docker run -it --rm --network msmnet ${name}:${tag} psql -h msm -U postgres
