#include <cassert>
#include <cstring>
#include "../Jetpack/BenchPairFlow.h"
using namespace benchFlow;
int main() {
  Flow flow;
  assert(flow.start(1800000000,100));
  assert(!flow.start(1800000000,200));
  assert(flow.next(300,true,false)==Job::create);
  flow.done(Job::create,true,400,1800000300,false);
  assert(flow.state==State::lookup);
  assert(flow.next(5399,true,true)==Job::none);
  assert(flow.next(5400,true,true)==Job::poll);
  flow.done(Job::poll,true,5500,1800000300,true);
  assert(flow.state==State::compare);
  assert(flow.next(5600,true,true)==Job::none);
  assert(flow.next(5700,true,false)==Job::none);
  assert(flow.next(5800,true,false)==Job::none);
  assert(flow.next(5900,true,true)==Job::none);
  assert(flow.next(6000,true,true)==Job::sign);
  assert(flow.next(6100,true,true)==Job::none);
  flow.done(Job::sign,true,6200,0,false);
  assert(flow.state==State::proof && !flow.active());
  assert(!flow.start(1800000020,7000));
  Flow cancel;
  assert(cancel.start(1800000000,100));
  assert(cancel.next(200,true,false)==Job::create);
  cancel.stop();
  cancel.done(Job::create,true,300,1800000300,false);
  assert(cancel.next(400,true,false)==Job::cancel);
  cancel.done(Job::cancel,true,500,0,false);
  assert(cancel.state==State::cancelled);
  Flow late;
  assert(late.start(1800000000,100));
  assert(late.next(200,true,false)==Job::create);
  late.done(Job::create,true,300,1800000005,false);
  assert(late.next(5100,true,true)==Job::none && late.state==State::expired);
}
