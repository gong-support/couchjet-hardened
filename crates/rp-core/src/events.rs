//! The event thread: the only caller of `EventSink::on_event`.
//!
//! rx and decode threads push into a bounded queue and never block on the sink. When the queue
//! is full, `Stats` events and reports are dropped; state events (and rumble/trigger updates,
//! whose latest value matters) are always queued. `Ended` closes the queue: it is the last
//! event delivered, and anything pushed after it is ignored.

use crate::{EventSink, Report, ReportHook, SessionEvent, lock};
use std::collections::VecDeque;
use std::sync::{Arc, Condvar, Mutex};

/// Items held before droppable ones are refused.
pub(crate) const CAPACITY: usize = 32;

pub(crate) enum Item {
    Event(SessionEvent),
    Report(Box<Report>),
}

impl Item {
    fn droppable(&self) -> bool {
        matches!(self, Item::Report(_) | Item::Event(SessionEvent::Stats(_)))
    }
}

#[derive(Default)]
struct State {
    items: VecDeque<Item>,
    closed: bool,
    dropped: u64,
}

#[derive(Default)]
pub(crate) struct EventQueue {
    state: Mutex<State>,
    cv: Condvar,
}

impl EventQueue {
    /// Returns false if the item was dropped (queue full and droppable, or already closed).
    fn push_item(&self, item: Item) -> bool {
        let mut s = lock(&self.state);
        if s.closed {
            return false;
        }
        if item.droppable() && s.items.len() >= CAPACITY {
            s.dropped += 1;
            return false;
        }
        if matches!(item, Item::Event(SessionEvent::Ended { .. })) {
            s.closed = true;
        }
        s.items.push_back(item);
        self.cv.notify_one();
        true
    }

    pub(crate) fn push(&self, ev: SessionEvent) -> bool {
        self.push_item(Item::Event(ev))
    }

    pub(crate) fn push_report(&self, r: Report) -> bool {
        self.push_item(Item::Report(Box::new(r)))
    }

    /// Blocks for the next item; None once `Ended` has been taken.
    fn pop(&self) -> Option<Item> {
        let mut s = lock(&self.state);
        loop {
            if let Some(i) = s.items.pop_front() {
                return Some(i);
            }
            if s.closed {
                return None;
            }
            s = self.cv.wait(s).unwrap_or_else(|e| e.into_inner());
        }
    }

    #[cfg(test)]
    fn dropped(&self) -> u64 {
        self.state.lock().unwrap().dropped
    }
}

pub(crate) fn spawn(sink: Arc<dyn EventSink>, mut report: Option<ReportHook>) -> Arc<EventQueue> {
    let q = Arc::new(EventQueue::default());
    let qt = q.clone();
    let r = std::thread::Builder::new().name("rp-events".into()).spawn(move || {
        crate::qos::set_current(crate::qos::Qos::UserInitiated);
        while let Some(item) = qt.pop() {
            match item {
                Item::Event(ev) => sink.on_event(ev),
                Item::Report(r) => {
                    if let Some(f) = report.as_mut() {
                        f(&r)
                    }
                }
            }
        }
    });
    if let Err(e) = r {
        // Without an event thread nothing could ever be delivered; fail loudly.
        panic!("rp-core: cannot spawn the event thread: {e}");
    }
    q
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{SessionError, SessionStats};
    use std::sync::mpsc;
    use std::time::Duration;

    /// Blocks inside `on_event` until released, then records everything.
    struct SlowSink {
        gate: Mutex<bool>,
        cv: Condvar,
        seen: Mutex<Vec<SessionEvent>>,
        done: Mutex<Option<mpsc::Sender<()>>>,
    }

    impl EventSink for SlowSink {
        fn on_event(&self, ev: SessionEvent) {
            let mut open = self.gate.lock().unwrap();
            while !*open {
                open = self.cv.wait(open).unwrap();
            }
            drop(open);
            let end = matches!(ev, SessionEvent::Ended { .. });
            self.seen.lock().unwrap().push(ev);
            if end && let Some(tx) = self.done.lock().unwrap().take() {
                tx.send(()).unwrap();
            }
        }
    }

    #[test]
    fn full_queue_drops_stats_never_state_events() {
        let (tx, rx) = mpsc::channel();
        let sink = Arc::new(SlowSink {
            gate: Mutex::new(false),
            cv: Condvar::new(),
            seen: Mutex::new(vec![]),
            done: Mutex::new(Some(tx)),
        });
        let q = spawn(sink.clone(), None);
        // The event thread takes this one and blocks in the sink.
        assert!(q.push(SessionEvent::Connecting));
        std::thread::sleep(Duration::from_millis(20));
        let stats = SessionEvent::Stats(SessionStats::default());
        let mut accepted = 0;
        for _ in 0..200 {
            accepted += q.push(stats.clone()) as usize;
        }
        assert_eq!(accepted, CAPACITY);
        assert!(q.dropped() >= 200 - CAPACITY as u64);
        // State events go in even though the queue is full.
        assert!(q.push(SessionEvent::Streaming { width: 1920, height: 1080, codec: crate::Codec::H265, hdr: false }));
        assert!(q.push(SessionEvent::Rumble(Default::default())));
        assert!(q.push(SessionEvent::Ended { error: Some(SessionError::ConnectionLost) }));
        // Closed: nothing after Ended.
        assert!(!q.push(SessionEvent::Reconnecting));
        *sink.gate.lock().unwrap() = true;
        sink.cv.notify_all();
        rx.recv_timeout(Duration::from_secs(5)).expect("Ended delivered");
        let seen = sink.seen.lock().unwrap();
        assert_eq!(seen.len(), 1 + CAPACITY + 3);
        assert_eq!(seen[0], SessionEvent::Connecting);
        assert!(matches!(seen[seen.len() - 3], SessionEvent::Streaming { .. }));
        assert!(matches!(seen.last(), Some(SessionEvent::Ended { error: Some(SessionError::ConnectionLost) })));
    }

    #[test]
    fn reports_go_to_the_hook_on_the_event_thread() {
        struct Null;
        impl EventSink for Null {
            fn on_event(&self, _: SessionEvent) {}
        }
        let (tx, rx) = mpsc::channel();
        let q = spawn(
            Arc::new(Null),
            Some(Box::new(move |r: &Report| {
                tx.send((r.last, std::thread::current().name().map(String::from))).unwrap()
            })),
        );
        q.push_report(Report { last: true, ..Default::default() });
        let (last, name) = rx.recv_timeout(Duration::from_secs(5)).unwrap();
        assert!(last);
        assert_eq!(name.as_deref(), Some("rp-events"));
        q.push(SessionEvent::Ended { error: None });
    }
}
