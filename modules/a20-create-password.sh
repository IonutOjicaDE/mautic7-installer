#!/bin/bash

DB_PASSWORD=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
[[ ${#DB_PASSWORD} == 48 ]] || fail 'Could not generate the database password.'
ADMIN_PASSWORD=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
[[ ${#ADMIN_PASSWORD} == 48 ]] || fail 'Could not generate the administrator password.'
ADMIN_PASSWORD+="Aa1!"
