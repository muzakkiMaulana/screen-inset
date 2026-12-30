#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Idle,
    Starting(u64),
    Showing(u64),
    Suspended,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Action {
    None,
    Start(u64),
    Present(u64),
    Pause,
    Restore,
}

#[derive(Debug)]
pub struct Session {
    phase: Phase,
    generation: u64,
    blockers: u8,
}

impl Default for Session {
    fn default() -> Self {
        Self {
            phase: Phase::Idle,
            generation: 0,
            blockers: 0,
        }
    }
}

impl Session {
    pub fn phase(&self) -> Phase {
        self.phase
    }

    pub fn activate(&mut self) -> Action {
        if self.phase != Phase::Idle || self.blockers != 0 {
            return Action::None;
        }
        self.start()
    }

    fn start(&mut self) -> Action {
        self.generation = self.generation.wrapping_add(1);
        self.phase = Phase::Starting(self.generation);
        Action::Start(self.generation)
    }

    pub fn first_frame(&mut self, token: u64) -> Action {
        if self.phase != Phase::Starting(token) {
            return Action::None;
        }
        self.phase = Phase::Showing(token);
        Action::Present(token)
    }

    pub fn failed(&mut self, token: u64) -> Action {
        if self.phase == Phase::Starting(token) || self.phase == Phase::Showing(token) {
            return self.stop();
        }
        Action::None
    }

    pub fn stop(&mut self) -> Action {
        if self.phase == Phase::Idle {
            return Action::None;
        }
        self.phase = Phase::Idle;
        Action::Restore
    }

    pub fn set_blocker(&mut self, mask: u8, blocked: bool) -> Action {
        if blocked {
            self.blockers |= mask;
            if matches!(self.phase, Phase::Starting(_) | Phase::Showing(_)) {
                self.phase = Phase::Suspended;
                return Action::Pause;
            }
        } else {
            self.blockers &= !mask;
            if self.blockers == 0 && self.phase == Phase::Suspended {
                return self.start();
            }
        }
        Action::None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn activation_waits_for_a_valid_frame() {
        let mut s = Session::default();
        assert_eq!(s.activate(), Action::Start(1));
        assert_eq!(s.first_frame(2), Action::None);
        assert_eq!(s.first_frame(1), Action::Present(1));
    }

    #[test]
    fn wake_waits_for_unlock_and_drops_old_capture_callbacks() {
        let mut s = Session::default();
        s.activate();
        s.first_frame(1);
        assert_eq!(s.set_blocker(1, true), Action::Pause);
        assert_eq!(s.set_blocker(2, true), Action::None);
        assert_eq!(s.set_blocker(1, false), Action::None);
        assert_eq!(s.set_blocker(2, false), Action::Start(2));
        assert_eq!(s.failed(1), Action::None);
        assert_eq!(s.first_frame(2), Action::Present(2));
    }

    #[test]
    fn stop_while_suspended_prevents_automatic_restart() {
        let mut s = Session::default();
        s.activate();
        s.set_blocker(1, true);
        assert_eq!(s.stop(), Action::Restore);
        assert_eq!(s.set_blocker(1, false), Action::None);
        assert_eq!(s.phase(), Phase::Idle);
    }

    #[test]
    fn failed_resume_falls_back_and_waits_for_manual_activation() {
        let mut s = Session::default();
        s.activate();
        s.set_blocker(1, true);
        assert_eq!(s.set_blocker(1, false), Action::Start(2));
        assert_eq!(s.failed(2), Action::Restore);
        assert_eq!(s.set_blocker(1, false), Action::None);
        assert_eq!(s.activate(), Action::Start(3));
    }
}
