/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Subprocesses the runner starts: a child leading its own process group, killed with it when dropped,
// ABOUTME: and the tasks that drain its pipes — so an error path or Ctrl-C leaks no tree and no pipe blocks.

use std::io;
use std::process::ExitStatus;

use tokio::io::{AsyncRead, AsyncReadExt};
use tokio::process::{Child, Command};
use tokio::task::JoinHandle;
use tracing::{debug, warn};

#[cfg(unix)]
use nix::sys::signal::{Signal, kill};
#[cfg(unix)]
use nix::unistd::Pid;

/// A spawned child leading its own process group (pgid == pid on unix).
///
/// A `sh -c '<cmd>'` forks `<cmd>`, a `npm run dev` forks `node`: signalling
/// only the direct child orphans the rest, which keeps the output pipes open
/// and the port bound. Every signal here goes to the group instead. Dropping a
/// `GroupChild` whose process has not been reaped SIGKILLs the group, so a
/// run that fails, or is interrupted, before its `kill:` step still leaves
/// nothing behind — also when the leader has already exited and left a forked
/// helper running. On platforms without process groups the direct child is
/// killed on drop.
#[derive(Debug)]
pub struct GroupChild {
    label: String,
    child: Child,
    /// The group id, recorded at spawn: it outlives the leader's reap, so a
    /// helper the leader forked is still reached after the leader exited.
    /// The kernel does not reuse it while any member of the group lives.
    #[cfg(unix)]
    pgid: Option<Pid>,
}

impl GroupChild {
    /// Spawn `cmd` as the leader of a fresh process group, labelled `label` in logs.
    ///
    /// # Errors
    ///
    /// The [`io::Error`] `Command::spawn` returns.
    pub fn spawn(label: &str, cmd: &mut Command) -> io::Result<Self> {
        cmd.kill_on_drop(true);
        #[cfg(unix)]
        cmd.process_group(0);
        let child = cmd.spawn()?;
        #[cfg(unix)]
        let pgid = child
            .id()
            .and_then(|pid| i32::try_from(pid).ok())
            .map(Pid::from_raw);
        Ok(Self {
            label: label.to_owned(),
            child,
            #[cfg(unix)]
            pgid,
        })
    }

    /// The underlying child, for taking its piped streams.
    pub const fn child_mut(&mut self) -> &mut Child {
        &mut self.child
    }

    /// Wait for the direct child to exit.
    ///
    /// # Errors
    ///
    /// The [`io::Error`] the wait returns.
    pub async fn wait(&mut self) -> io::Result<ExitStatus> {
        self.child.wait().await
    }

    /// Ask the whole group to stop (`SIGTERM`). A no-op where process groups
    /// do not exist; [`Self::kill`] still ends the direct child there.
    pub fn terminate(&self) {
        #[cfg(unix)]
        self.signal(Signal::SIGTERM);
    }

    /// Kill the whole group, then the direct child, and reap it. Ends the
    /// direct child on every platform.
    ///
    /// # Errors
    ///
    /// The [`io::Error`] killing or reaping the direct child returns.
    pub async fn kill(&mut self) -> io::Result<()> {
        #[cfg(unix)]
        {
            self.signal(Signal::SIGKILL);
            // The group is gone: once its last member is reaped the kernel may
            // give its id to another group, which a later drop must not signal.
            self.pgid = None;
        }
        self.child.kill().await
    }

    /// Send `signal` to the group, also after the leader has been reaped. A
    /// failure (the group already gone) is logged, not returned.
    #[cfg(unix)]
    fn signal(&self, signal: Signal) {
        let Some(pgid) = self.pgid else {
            warn!(label = %self.label, "no process group id recorded; not signalling");
            return;
        };
        // A negative pid targets the process group whose id is the leader's pid.
        match kill(Pid::from_raw(-pgid.as_raw()), signal) {
            Ok(()) => debug!(label = %self.label, "sent {signal:?} to the process group"),
            Err(error) => {
                debug!(label = %self.label, %error, "{signal:?} to the process group failed");
            }
        }
    }
}

impl Drop for GroupChild {
    fn drop(&mut self) {
        // A group already killed has no id left to signal.
        #[cfg(unix)]
        if self.pgid.is_some() {
            self.signal(Signal::SIGKILL);
        }
    }
}

/// Read `stream` to its end on a task of its own, so a child that writes more
/// than a pipe holds never blocks waiting for a reader.
pub fn drain<R>(stream: Option<R>) -> JoinHandle<Vec<u8>>
where
    R: AsyncRead + Unpin + Send + 'static,
{
    tokio::spawn(async move {
        let mut buf = Vec::new();
        if let Some(mut stream) = stream
            && let Err(error) = stream.read_to_end(&mut buf).await
        {
            warn!(%error, "reading subprocess output failed");
        }
        buf
    })
}

/// What a [`drain`] task read; empty, with a warning, if the task failed.
pub async fn joined(task: JoinHandle<Vec<u8>>) -> Vec<u8> {
    match task.await {
        Ok(buf) => buf,
        Err(error) => {
            warn!(%error, "subprocess output reader did not join");
            Vec::new()
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use std::error::Error as StdError;
    use std::process::Stdio;
    use std::result::Result as StdResult;
    use std::time::Duration;

    use tempfile::tempdir;
    use tokio::fs;
    use tokio::time::sleep;

    use super::*;

    type TestResult = StdResult<(), Box<dyn StdError>>;

    /// Dropping the handle stops the grandchild a shell forked, not only the
    /// shell: the marker the grandchild would write after the drop never
    /// appears.
    #[tokio::test]
    async fn dropping_the_handle_kills_the_whole_group() -> TestResult {
        let dir = tempdir()?;
        let marker = dir.path().join("survived");
        let script = format!("sleep 1 && touch '{}'", marker.display());
        let mut cmd = Command::new("/bin/sh");
        cmd.arg("-c")
            .arg(format!("({script}) & wait"))
            .stdin(Stdio::null());
        let child = GroupChild::spawn("drop-test", &mut cmd)?;
        sleep(Duration::from_millis(100)).await;
        drop(child);
        sleep(Duration::from_millis(1500)).await;
        if fs::try_exists(&marker).await? {
            return Err("the forked grandchild outlived the dropped group".into());
        }
        Ok(())
    }

    /// A helper the leader forked is stopped when the handle drops, even
    /// though the leader itself already exited and was reaped.
    #[tokio::test]
    async fn dropping_a_reaped_leader_still_kills_its_helpers() -> TestResult {
        let dir = tempdir()?;
        let marker = dir.path().join("survived");
        let script = format!("(sleep 1 && touch '{}') &", marker.display());
        let mut cmd = Command::new("/bin/sh");
        cmd.arg("-c").arg(script).stdin(Stdio::null());
        let mut child = GroupChild::spawn("reaped-test", &mut cmd)?;
        child.wait().await?;
        drop(child);
        sleep(Duration::from_millis(1500)).await;
        if fs::try_exists(&marker).await? {
            return Err("the helper outlived its reaped leader's handle".into());
        }
        Ok(())
    }

    #[tokio::test]
    async fn kill_reaps_the_direct_child() -> TestResult {
        let mut cmd = Command::new("/bin/sh");
        cmd.arg("-c").arg("sleep 30").stdin(Stdio::null());
        let mut child = GroupChild::spawn("kill-test", &mut cmd)?;
        child.kill().await?;
        if child.child_mut().id().is_some() {
            return Err("the killed child was not reaped".into());
        }
        Ok(())
    }
}
