/*
 * DFive-Cfx Security Component: dfive-guard
 * Standalone module integrity scanner, anti-dump hook detector, and signed heartbeat responder.
 */

#include "StdInc.h"
#include "ComponentLoader.h"

namespace dfive::guard
{
	void StartGuard();
	void StopGuard();
}

class DFiveGuardComponent : public Component
{
public:
	virtual bool Initialize() override
	{
		InitFunctionBase::RunAll();
		dfive::guard::StartGuard();
		return true;
	}

	virtual bool DoGameLoad(void* module) override
	{
		HookFunction::RunAll();
		return true;
	}

	virtual bool Shutdown() override
	{
		dfive::guard::StopGuard();
		return true;
	}
};

extern "C" DLL_EXPORT Component* CreateComponent()
{
	return new DFiveGuardComponent();
}
