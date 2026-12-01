//! Mic flow (`docs/rp-core-api.md`): MIC_CONNECT once per session, at start if
//! `cfg.microphone`, otherwise on the first unmute; each is followed by MIC_TOGGLE. Later
//! toggles send only MIC_TOGGLE. Frames are accepted only after MIC_CONNECT and while unmuted.
//! (The two MIC_TOGGLE(unmuted) right after the session id are sent by `rp_proto::ctrl`.)

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum MicCmd {
    Connect,
    Toggle { muted: bool },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct MicState {
    connected: bool,
    muted: bool,
}

impl MicState {
    pub(crate) fn new(microphone: bool) -> (Self, Vec<MicCmd>) {
        if microphone {
            (Self { connected: true, muted: false }, vec![MicCmd::Connect, MicCmd::Toggle { muted: false }])
        } else {
            (Self { connected: false, muted: true }, vec![])
        }
    }

    pub(crate) fn set_muted(&mut self, muted: bool) -> Vec<MicCmd> {
        if !self.connected {
            if muted {
                return vec![];
            }
            *self = Self { connected: true, muted: false };
            return vec![MicCmd::Connect, MicCmd::Toggle { muted: false }];
        }
        if muted == self.muted {
            return vec![];
        }
        self.muted = muted;
        vec![MicCmd::Toggle { muted }]
    }

    pub(crate) fn accepts(&self) -> bool {
        self.connected && !self.muted
    }

    /// The console session was re-established (1440p fallback / codec retry): it has never
    /// seen MIC_CONNECT, so replay the current state.
    pub(crate) fn replay(&self) -> Vec<MicCmd> {
        if self.connected { vec![MicCmd::Connect, MicCmd::Toggle { muted: self.muted }] } else { vec![] }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use MicCmd::*;

    #[test]
    fn connect_on_first_unmute_then_toggles_only() {
        let (mut m, cmds) = MicState::new(false);
        assert!(cmds.is_empty());
        assert!(!m.accepts(), "frames before MIC_CONNECT are dropped");
        assert_eq!(m.set_muted(true), []);
        assert!(!m.accepts());
        assert_eq!(m.set_muted(false), [Connect, Toggle { muted: false }]);
        assert!(m.accepts());
        assert_eq!(m.set_muted(false), []);
        assert_eq!(m.set_muted(true), [Toggle { muted: true }]);
        assert!(!m.accepts(), "frames while muted are dropped");
        assert_eq!(m.set_muted(false), [Toggle { muted: false }], "no second MIC_CONNECT");
        assert!(m.accepts());
    }

    #[test]
    fn microphone_on_start_connects_immediately() {
        let (mut m, cmds) = MicState::new(true);
        assert_eq!(cmds, [Connect, Toggle { muted: false }]);
        assert!(m.accepts());
        assert_eq!(m.set_muted(true), [Toggle { muted: true }]);
        assert_eq!(m.replay(), [Connect, Toggle { muted: true }]);
        assert_eq!(MicState::new(false).0.replay(), []);
    }

    /// Frames through the session-level filter and one packetizer: frame_index stays continuous
    /// across a mute.
    #[test]
    fn packetizer_index_is_continuous_across_mutes() {
        let (mut m, _) = MicState::new(false);
        let mut pk = rp_proto::mic::MicPacketizer::new(true);
        let mut sent = vec![];
        let mut feed = |m: &MicState, n: usize, sent: &mut Vec<u16>| {
            for _ in 0..n {
                if m.accepts()
                    && let Some(p) = pk.push(&[7u8; 40])
                {
                    sent.push(u16::from_be_bytes([p.buf[1], p.buf[2]]));
                }
            }
        };
        feed(&m, 3, &mut sent);
        m.set_muted(false);
        feed(&m, 2, &mut sent);
        m.set_muted(true);
        feed(&m, 5, &mut sent);
        m.set_muted(false);
        feed(&m, 2, &mut sent);
        assert_eq!(sent, [0, 1, 2, 3]);
    }
}
