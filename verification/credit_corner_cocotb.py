"""Supplemental regression: does not modify any frozen test or golden model."""
import cocotb
from tb.tests.test_credit_tracker import TrackerEnv

@cocotb.test()
async def test_saturated_simultaneous_free_and_return(dut):
    env=TrackerEnv(dut)
    await env.start()
    for _ in range(239):
        await env.cycle(buf_free=3)
    # Model and RTL are now at 255. Both fields represent 64 returned credits.
    await env.cycle(buf_free=3,crd_taken=1)
    # The existing lock-step checker must observe 255 - 64 + 1 = 192.
    out=await env.cycle()
    assert out['pend_0']==192 and out['pend_1']==192
