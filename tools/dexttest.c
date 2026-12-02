/* SPDX-License-Identifier: GPL-3.0-or-later */
/* Creates the DriverKit Ethernet interface without the radio, to check it. */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#include "netif.h"
static void lg(const char *l){puts(l);}
int main(int argc,char**argv){
	uint8_t mac[6]; char err[200]="", st[200]="";
	/* the adapter's own address: the interface keeps the first one it gets */
	unsigned m[6];
	if(argc!=2||sscanf(argv[1],"%x:%x:%x:%x:%x:%x",m,m+1,m+2,m+3,m+4,m+5)!=6){puts("usage: dexttest <adapter MAC>");return 64;}
	for(int i=0;i<6;i++)mac[i]=m[i];
	setvbuf(stdout,0,_IOLBF,0);
	struct netif *n=netif_dext_create(mac,lg,err,sizeof err);
	if(!n){printf("FAIL: %s\n",err);return 1;}
	puts("created"); sleep(2);
	n->ops->set_link(n,true); sleep(8);
	n->ops->status(n,st,sizeof st); puts(st);
	fflush(stdout);
	system("ifconfig $(ifconfig -l | tr ' ' '\\n' | tail -1) ; networksetup -listallhardwareports; networksetup -listallnetworkservices");
	n->ops->set_link(n,false); n->ops->destroy(n); return 0;
}
