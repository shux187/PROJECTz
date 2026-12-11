"""Properties of the payroll that Hypothesis checks on titanoboa's local EVM.

For any rate, start, cliff and funds, and at any time, a stream earns exactly what the model in
conftest.py says. Over any sequence of streams opened, topped up, withdrawn from, cancelled and
left to run, by the right people and the wrong ones, the tokens the payroll holds are exactly what
it owes. Each worker is paid what the model says. What's earned never goes down.
"""

import boa
from conftest import (
    DAY,
    MAX_FUNDED,
    SCALE,
    deploy_payroll,
    deploy_token,
    fund,
    model_earned,
    now,
)
from hypothesis import HealthCheck, given, settings
from hypothesis import strategies as st
from hypothesis.stateful import (
    Bundle,
    RuleBasedStateMachine,
    consumes,
    invariant,
    precondition,
    rule,
)

# Rates from a millionth of a unit a second to the widest there is, and funds from a unit to the
# most a stream holds, with the usual sizes most often.
RATES = st.one_of(
    st.integers(1, 10**24), st.integers(1, 2**256 - 1), st.sampled_from([1, 2**256 - 1])
)
AMOUNTS = st.one_of(st.integers(1, 10**15), st.integers(1, MAX_FUNDED), st.just(MAX_FUNDED))
WAITS = st.one_of(st.integers(0, 3_600), st.integers(0, 400 * DAY), st.integers(0, 10**12))

# titanoboa runs each Hypothesis example in a snapshot of the chain that it rolls back afterwards,
# so each example deploys its own contracts.
EVM = {"deadline": None, "suppress_health_check": [HealthCheck.too_slow]}


@settings(max_examples=300, **EVM)
@given(
    rate=RATES,
    amount=AMOUNTS,
    delay=st.one_of(st.just(0), st.integers(1, 10**9)),
    cliff=st.one_of(st.just(0), st.integers(1, 10**9)),
    waits=st.lists(WAITS, min_size=1, max_size=4),
)
def test_a_stream_earns_what_the_model_says_at_any_time(rate, amount, delay, cliff, waits):
    token = deploy_token()
    payroll = deploy_payroll(token)
    employer, worker = boa.env.generate_address(), boa.env.generate_address()
    fund(token, payroll, employer, MAX_FUNDED)
    start = now() + delay
    with boa.env.prank(employer):
        sid = payroll.open(worker, rate, start if delay else 0, cliff, amount)
    assert payroll.streams(sid).cliff == start + cliff
    for wait in waits:
        boa.env.time_travel(seconds=wait)
        earned = payroll.earned(sid)
        assert earned == model_earned(rate, start, start + cliff, amount, now())
        assert payroll.withdrawable(sid) == earned
    ends = payroll.runs_out(sid)
    assert ends == start + -(-amount * SCALE // rate)


class Payroll(RuleBasedStateMachine):
    """Two employers paying three workers, with a model of every stream, of everything paid in,
    and of everything paid out."""

    streams = Bundle("streams")

    def __init__(self):
        super().__init__()
        self.token = deploy_token()
        self.payroll = deploy_payroll(self.token)
        self.employers = [boa.env.generate_address() for _ in range(2)]
        self.workers = [boa.env.generate_address() for _ in range(3)]
        self.stranger = boa.env.generate_address()
        for who in [*self.employers, self.stranger]:
            fund(self.token, self.payroll, who, 2**250)
        self.model: dict[int, dict] = {}
        self.paid_in = 0
        self.paid_out = 0
        self.last_earned: dict[int, int] = {}

    def earned(self, sid: int) -> int:
        s = self.model[sid]
        return model_earned(s["rate"], s["start"], s["cliff"], s["funded"], now())

    @rule(
        target=streams,
        employer=st.integers(0, 1),
        worker=st.integers(0, 2),
        rate=RATES,
        delay=st.one_of(st.just(0), st.integers(1, 30 * DAY)),
        cliff=st.one_of(st.just(0), st.integers(1, 60 * DAY)),
        amount=AMOUNTS,
    )
    def open(self, employer, worker, rate, delay, cliff, amount):
        who = self.employers[employer]
        start = now() + delay
        with boa.env.prank(who):
            sid = self.payroll.open(
                self.workers[worker], rate, start if delay else 0, cliff, amount
            )
        self.model[sid] = {
            "employer": who,
            "worker": self.workers[worker],
            "rate": rate,
            "start": start,
            "cliff": start + cliff,
            "funded": amount,
            "withdrawn": 0,
            "cancelled": False,
        }
        self.paid_in += amount
        return sid

    @rule(sid=streams, amount=AMOUNTS)
    def top_up(self, sid, amount):
        s = self.model[sid]
        with boa.env.prank(s["employer"]):
            if s["cancelled"]:
                with boa.reverts("StreamingPayroll: the stream is cancelled"):
                    self.payroll.top_up(sid, amount)
            elif s["funded"] + amount > MAX_FUNDED:
                with boa.reverts("StreamingPayroll: that's more than a stream can hold"):
                    self.payroll.top_up(sid, amount)
            else:
                self.payroll.top_up(sid, amount)
                s["funded"] += amount
                self.paid_in += amount

    @rule(data=st.data(), employer=st.integers(0, 1))
    def top_up_many(self, data, employer):
        who = self.employers[employer]
        theirs = sorted(i for i, s in self.model.items() if s["employer"] == who)
        if not theirs:
            return
        ids = data.draw(st.lists(st.sampled_from(theirs), min_size=1, max_size=8))
        amounts = data.draw(st.lists(st.integers(1, 10**15), min_size=len(ids), max_size=len(ids)))
        # The contract takes the streams in order, and refuses the batch at the first that fails.
        funded = {sid: self.model[sid]["funded"] for sid in ids}
        refused = None
        for sid, amount in zip(ids, amounts, strict=True):
            if self.model[sid]["cancelled"]:
                refused = "the stream is cancelled"
                break
            if funded[sid] + amount > MAX_FUNDED:
                refused = "that's more than a stream can hold"
                break
            funded[sid] += amount
        with boa.env.prank(who):
            if refused:
                with boa.reverts(f"StreamingPayroll: {refused}"):
                    self.payroll.top_up_many(ids, amounts)
                return
            self.payroll.top_up_many(ids, amounts)
        for sid, total in funded.items():
            self.model[sid]["funded"] = total
        self.paid_in += sum(amounts)

    @rule(sid=streams)
    def withdraw(self, sid):
        s = self.model[sid]
        owed = self.earned(sid) - s["withdrawn"]
        before = self.token.balanceOf(s["worker"])
        with boa.env.prank(s["worker"]):
            assert self.payroll.withdraw(sid) == owed
        assert self.token.balanceOf(s["worker"]) - before == owed
        s["withdrawn"] += owed
        self.paid_out += owed

    @rule(sid=streams)
    def cancel(self, sid):
        s = self.model[sid]
        with boa.env.prank(s["employer"]):
            if s["cancelled"]:
                with boa.reverts("StreamingPayroll: the stream is already cancelled"):
                    self.payroll.cancel(sid)
                return
            earned = self.earned(sid)
            before = self.token.balanceOf(s["employer"])
            self.payroll.cancel(sid)
        assert self.token.balanceOf(s["employer"]) - before == s["funded"] - earned
        self.paid_out += s["funded"] - earned
        s["funded"] = earned
        s["cancelled"] = True

    @rule(sid=consumes(streams))
    def forget(self, sid):
        """Stops picking a stream, so the others come up more often. The model keeps it."""

    @rule(sid=streams, action=st.sampled_from(["withdraw", "cancel", "top_up"]))
    def the_wrong_person_is_refused(self, sid, action):
        s = self.model[sid]
        wrong = s["employer"] if action == "withdraw" else s["worker"]
        reason = {
            "withdraw": "only the worker can withdraw",
            "cancel": "only the employer can cancel",
            "top_up": "only the employer can top up",
        }[action]
        call = {
            "withdraw": lambda: self.payroll.withdraw(sid),
            "cancel": lambda: self.payroll.cancel(sid),
            "top_up": lambda: self.payroll.top_up(sid, 1),
        }[action]
        for who in (wrong, self.stranger):
            with boa.env.prank(who), boa.reverts(f"StreamingPayroll: {reason}"):
                call()

    @rule(seconds=WAITS)
    def wait(self, seconds):
        boa.env.time_travel(seconds=seconds)

    @precondition(lambda self: self.model)
    @invariant()
    def the_tokens_held_are_exactly_what_is_owed(self):
        owed = sum(s["funded"] - s["withdrawn"] for s in self.model.values())
        assert self.token.balanceOf(self.payroll.address) == owed == self.paid_in - self.paid_out

    @precondition(lambda self: self.model)
    @invariant()
    def every_stream_earns_what_the_model_says(self):
        for sid, s in self.model.items():
            earned = self.payroll.earned(sid)
            assert earned == self.earned(sid)
            assert s["withdrawn"] <= earned <= s["funded"]
            assert self.payroll.withdrawable(sid) == earned - s["withdrawn"]
            assert earned >= self.last_earned.get(sid, 0)
            self.last_earned[sid] = earned
            stream = self.payroll.streams(sid)
            assert (stream.funded, stream.withdrawn, stream.cancelled) == (
                s["funded"],
                s["withdrawn"],
                s["cancelled"],
            )


Payroll.TestCase.settings = settings(max_examples=60, stateful_step_count=40, **EVM)
test_the_payroll_always_owes_exactly_what_it_holds = Payroll.TestCase
