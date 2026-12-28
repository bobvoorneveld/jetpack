#include <cassert>
#include <cstring>
#include "../Jetpack/LocalTrust.h"

using namespace localTrust;

int main() {
  const char* command=
    "trust:09AF12CD:0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF";
  Credentials credentials{};
  assert(parse(command,std::strlen(command),credentials));
  assert(!std::strcmp(credentials.id,"09AF12CD"));
  assert(!std::strcmp(credentials.secret,
    "0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF"));
  assert(!parse("trust:09AF12CG:0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF",79,credentials));
  assert(!parse("trust:09AF12CD:0123456789abcdef0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF",79,credentials));

  Flow flow;
  assert(!flow.begin(command,std::strlen(command),100,false));
  assert(flow.begin(command,std::strlen(command),100,true));
  assert(flow.state==State::waiting && flow.code==0);
  assert(!flow.begin(command,std::strlen(command),101,true));
  assert(flow.label(101)==Label::wait);
  assert(!flow.confirm(200,false));
  assert(flow.confirm(201,true));
  assert(flow.state==State::persisting);
  flow.persisted(true,202);
  assert(flow.state==State::saved && flow.label(202)==Label::saved);
  flow.disconnect();
  assert(flow.state==State::saved && flow.label(203)==Label::saved);
  flow.cancel(); // Late cancellation queued during the write.
  flow.fail(204);
  assert(flow.label(5201)==Label::saved && !flow.stopService);
  assert(flow.expire(5202));
  assert(flow.stopService);

  Flow leadingZeros;
  leadingZeros.random=42;
  assert(leadingZeros.begin(command,std::strlen(command),UINT32_MAX-10,true));
  assert(leadingZeros.code==42);
  assert(leadingZeros.label(UINT32_MAX-10)==Label::wait);
  assert(!leadingZeros.expire(44988));
  assert(leadingZeros.expire(44989));
  assert(leadingZeros.state==State::error);

  Flow cancelled;
  assert(cancelled.begin(command,std::strlen(command),10,true));
  cancelled.disconnect();
  assert(cancelled.state==State::off);
  assert(!cancelled.confirm(11,true));
  assert(cancelled.begin(command,std::strlen(command),20,true));
  cancelled.cancel();
  assert(cancelled.state==State::off);
  assert(cancelled.begin(command,std::strlen(command),30,true));
  cancelled.fail(31);
  assert(cancelled.state==State::error && cancelled.label(31)==Label::error);

  Restart restart;
  assert(!restart.arm(100,false,true,true));
  assert(!restart.arm(100,true,false,true));
  assert(!restart.arm(100,true,true,false));
  assert(restart.arm(100,true,true,true));
  assert(restart.pending() && restart.blocksControls());
  assert(!restart.ready(3099,false,true));
  assert(!restart.ready(3100,true,true));
  assert(!restart.ready(3100,false,false));
  assert(restart.ready(3100,false,true));
  assert(!restart.ready(3101,false,true));

  Restart rolloverRestart;
  assert(rolloverRestart.arm(UINT32_MAX-1000,true,true,true));
  assert(!rolloverRestart.ready(1998,false,true));
  assert(rolloverRestart.ready(1999,false,true));

  Restart expiredBootstrap;
  assert(!expiredBootstrap.arm(900000,true,true,false));
  assert(!expiredBootstrap.pending());

  Recovery recovery;
  assert(!recovery.tick(100,true,true));
  assert(!recovery.tick(5100,true,true));
  assert(recovery.takePrompt());
  assert(!recovery.takePrompt());
  assert(!recovery.tick(5101,false,true));
  assert(recovery.tick(5200,true,true));
  assert(!recovery.tick(5201,false,true));
  Recovery expired;
  assert(!expired.tick(100,true,true));
  assert(!expired.tick(5100,true,true));
  assert(!expired.tick(5101,false,true));
  assert(!expired.tick(15101,false,true));
  assert(!expired.tick(15102,true,true));
  Recovery blocked;
  assert(!blocked.tick(0,true,false));
  assert(!blocked.tick(6000,false,false));
}
