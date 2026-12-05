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
// ABOUTME: Subprocesses the runner starts: a child killed with its whole tree when dropped (process group on unix,
// ABOUTME: taskkill /T on Windows), and the tasks that drain its pipes — so an error path or Ctrl-C leaks nothing.

use std::io;
use std::process::ExitStatus;
#[cfg(windows)]
use std::process::{Command as StdCommand, Stdio};

use tokio::io::{AsyncRead, AsyncReadExt};
use tokio::process::{Child, Command};
use tokio::task::JoinHandle;
use tracing::{debug, warn};

#[cfg(unix)]
use nix::sys::signal::{Signal, kill};
#[cfg(unix)]
use nix::unistd::Pid;

/// Kill the process tree rooted at `id`, by the means the platform has: on
/// unix SIGKILL to the process group `id` leads (a child [`GroupChild`] or
/// git spawned with `process_group(0)`), on Windows `taskkill /T /F`, which
/// ends the process and every process it started. A failure (the tree is
/// already gone) is logged, not returned.
pub fn kill_tree(label: &str, id: u32) {
    #[cfg(unix)]
    signal_group(label, id, Signal::SIGKILL);
    #[cfg(windows)]
    {
        let status = StdCommand::new("taskkill")
            .args(["/T", "/F", "/PID", &id.to_string()])
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status();
        match status {
            Ok(status) if status.success() => debug!(label, "taskkill ended the process tree"),
            Ok(status) => debug!(label, %status, "taskkill did not end the process tree"),
            Err(error) => warn!(label, %error, "taskkill could not run"),
        }
    }
    #[cfg(not(any(unix, windows)))]
    debug!(label, id, "no way to kill a process tree on this platform");
}

/// Send `signal` to the process group `id` leads.
#[cfg(unix)]
fn signal_group(label: &str, id: u32, signal: Signal) {
    let Ok(pid) = i32::try_from(id) else {
        warn!(label, id, "process id out of range; not signalling");
        return;
    };
    // A negative pid targets the process group whose id is the leader's pid.
    match kill(Pid::from_raw(-pid), signal) {
        Ok(()) => debug!(label, "sent {signal:?} to the process group"),
        Err(error) => debug!(label, %error, "{signal:?} to the process group failed"),
    }
}

/// A spawned child that is killed with its whole tree: on unix it leads its
/// own process group (pgid == pid), on Windows its tree is ended by
/// `taskkill /T`.
///
/// A `sh -c '<cmd>'` forks `<cmd>`, a `npm run dev` forks `node`: signalling
/// only the direct child orphans the rest, which keeps the output pipes open
/// and the port bound. Every kill here goes to the tree instead. Dropping a
/// `GroupChild` that was not killed kills the tree, so a run that fails, or
/// is interrupted, before its `kill:` step still leaves nothing behind — also
/// when the leader has already exited and left a forked helper running (on
/// unix; Windows finds a tree through its live root only).
#[derive(Debug)]
pub struct GroupChild {
    label: String,
    child: Child,
    /// The tree's root id, recorded at spawn: on unix the group id, which
    /// outlives the leader's reap, so a helper the leader forked is still
    /// reached after the leader exited. The kernel does not reuse it while any
    /// member of the group lives; once the tree is killed it is cleared.
    tree: Option<u32>,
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
        let tree = child.id();
        Ok(Self {
            label: label.to_owned(),
            child,
            tree,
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

    /// Ask the whole group to stop (`SIGTERM`). Windows has no such request
    /// for a console tree, so there [`Self::kill`], which follows, ends it.
    pub fn terminate(&self) {
        #[cfg(unix)]
        if let Some(id) = self.tree {
            signal_group(&self.label, id, Signal::SIGTERM);
        }
        #[cfg(windows)]
        debug!(label = %self.label, "no graceful stop for a console tree; the kill that follows ends it");
    }

    /// Kill the whole tree, then the direct child, and reap it.
    ///
    /// # Errors
    ///
    /// The [`io::Error`] killing or reaping the direct child returns.
    pub async fn kill(&mut self) -> io::Result<()> {
        // Taken: once its last member is reaped the kernel may give the id to
        // another group, which a later drop must not kill.
        if let Some(id) = self.tree.take() {
            kill_tree(&self.label, id);
        }
        self.child.kill().await
    }
}

impl Drop for GroupChild {
    fn drop(&mut self) {
        if let Some(id) = self.tree.take() {
            kill_tree(&self.label, id);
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
