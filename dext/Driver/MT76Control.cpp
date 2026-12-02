/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <DriverKit/DriverKit.h>
#include <os/log.h>

#include "MT76Control.h"
#include "MT76Ethernet.h"

#define LOG(fmt, ...) os_log(OS_LOG_DEFAULT, "MT76Control: " fmt, ##__VA_ARGS__)

struct MT76Control_IVars {
	IOLock *lock;
	MT76Ethernet *ethernet;
};

bool MT76Control::init()
{
	if (!super::init())
		return false;
	ivars = IONewZero(MT76Control_IVars, 1);
	if (!ivars)
		return false;
	ivars->lock = IOLockAlloc();
	return ivars->lock != nullptr;
}

void MT76Control::free()
{
	if (ivars) {
		OSSafeReleaseNULL(ivars->ethernet);
		if (ivars->lock)
			IOLockFree(ivars->lock);
	}
	IOSafeDeleteNULL(ivars, MT76Control_IVars, 1);
	super::free();
}

kern_return_t IMPL(MT76Control, Start)
{
	kern_return_t ret = Start(provider, SUPERDISPATCH);

	if (ret != kIOReturnSuccess)
		return ret;
	ret = RegisterService();
	LOG("started: 0x%x", ret);
	return ret;
}

kern_return_t IMPL(MT76Control, Stop)
{
	return Stop(provider, SUPERDISPATCH);
}

kern_return_t IMPL(MT76Control, NewUserClient)
{
	IOService *service = nullptr;
	kern_return_t ret;

	if (type != 0)
		return kIOReturnBadArgument;
	ret = Create(this, "UserClientProperties", &service);
	if (ret != kIOReturnSuccess) {
		LOG("cannot create a user client: 0x%x", ret);
		return ret;
	}
	*userClient = OSDynamicCast(IOUserClient, service);
	if (!*userClient) {
		service->release();
		return kIOReturnError;
	}
	return kIOReturnSuccess;
}

kern_return_t MT76Control::CreateInterface(const uint8_t *mac)
{
	kern_return_t ret = kIOReturnSuccess;

	IOLockLock(ivars->lock);
	if (!ivars->ethernet) {
		IOService *service = nullptr;

		ret = Create(this, "EthernetProperties", &service);
		if (ret == kIOReturnSuccess) {
			ivars->ethernet = OSDynamicCast(MT76Ethernet, service);
			if (!ivars->ethernet) {
				service->release();
				ret = kIOReturnError;
			}
		}
		if (ret != kIOReturnSuccess)
			LOG("cannot create the Ethernet service: 0x%x", ret);
	}
	if (ret == kIOReturnSuccess)
		ret = ivars->ethernet->CreateInterface(mac);
	IOLockUnlock(ivars->lock);
	return ret;
}

IOService *MT76Control::Ethernet()
{
	return ivars->ethernet;
}
