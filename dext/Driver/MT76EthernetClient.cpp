/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <DriverKit/DriverKit.h>
#include <DriverKit/OSData.h>

#include "MT76Control.h"
#include "MT76Ethernet.h"
#include "MT76EthernetClient.h"
#include "mt76_dext_abi.h"

struct MT76EthernetClient_IVars {
	MT76Control *control;
};

bool MT76EthernetClient::init()
{
	if (!super::init())
		return false;
	ivars = IONewZero(MT76EthernetClient_IVars, 1);
	return ivars != nullptr;
}

void MT76EthernetClient::free()
{
	IOSafeDeleteNULL(ivars, MT76EthernetClient_IVars, 1);
	super::free();
}

MT76Ethernet *MT76EthernetClient::ethernet()
{
	return OSDynamicCast(MT76Ethernet, ivars->control->Ethernet());
}

kern_return_t IMPL(MT76EthernetClient, Start)
{
	kern_return_t ret = Start(provider, SUPERDISPATCH);

	if (ret != kIOReturnSuccess)
		return ret;
	ivars->control = OSDynamicCast(MT76Control, provider);
	if (!ivars->control)
		return kIOReturnBadArgument;
	return kIOReturnSuccess;
}

kern_return_t IMPL(MT76EthernetClient, Stop)
{
	if (ivars->control) {
		/* The daemon is gone, so the link is too. */
		MT76Ethernet *e = ethernet();

		if (e)
			e->ClientClosed();
		ivars->control = nullptr;
	}
	return Stop(provider, SUPERDISPATCH);
}

kern_return_t MT76EthernetClient::ExternalMethod(uint64_t selector,
	IOUserClientMethodArguments *a,
	const IOUserClientMethodDispatch *dispatch, OSObject *target,
	void *reference)
{
	if (!ivars->control)
		return kIOReturnNotAttached;
	MT76Ethernet *driver = ethernet();

	/* Everything but creation needs the interface to exist. */
	if (!driver && selector != kMT76SelectorCreate)
		return kIOReturnNotReady;
	switch (selector) {
	case kMT76SelectorCreate: {
		if (!a->structureInput ||
		    a->structureInput->getLength() != 6)
			return kIOReturnBadArgument;
		return ivars->control->CreateInterface(
			static_cast<const uint8_t *>(
				a->structureInput->getBytesNoCopy()));
	}
	case kMT76SelectorSetLink:
		if (a->scalarInputCount != 1)
			return kIOReturnBadArgument;
		return driver->SetLink(a->scalarInput[0] != 0);
	case kMT76SelectorArmTransmit:
		if (!a->completion)
			return kIOReturnBadArgument;
		return driver->ArmTransmit(this, a->completion);
	case kMT76SelectorKickReceive:
		return driver->ReceiveKick();
	default:
		return kIOReturnUnsupported;
	}
}

kern_return_t IMPL(MT76EthernetClient, CopyClientMemoryForType)
{
	MT76Ethernet *driver = ivars->control ? ethernet() : nullptr;

	if (type != MT76_MEMORY_RINGS || !driver)
		return kIOReturnBadArgument;
	return driver->CopyRings(memory);
}
