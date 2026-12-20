/*
 This file is part of TrollVNC
 Copyright (c) 2025 82Flex <82flex@gmail.com> and contributors

 This program is free software; you can redistribute it and/or modify
 it under the terms of the GNU General Public License version 2
 as published by the Free Software Foundation.

 This program is distributed in the hope that it will be useful,
 but WITHOUT ANY WARRANTY; without even the implied warranty of
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 GNU General Public License for more details.

 You should have received a copy of the GNU General Public License
 along with this program. If not, see <https://www.gnu.org/licenses/>.
*/

#import <TargetConditionals.h>

#if !TARGET_OS_SIMULATOR

#import <Foundation/Foundation.h>

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/utsname.h>
#include <unistd.h>

#ifdef __cplusplus
extern "C" {
#endif

#import "libproc.h"
#import "kern_memorystatus.h"

#ifdef __cplusplus
}
#endif

static BOOL TVNCQueryPidPriority(pid_t pid, int32_t *outPrio, int32_t *outLimit) {
    if (pid <= 0) {
        return NO;
    }
    memorystatus_priority_entry_t entry;
    memset(&entry, 0, sizeof(entry));
    int rc = memorystatus_control(MEMORYSTATUS_CMD_GET_PRIORITY_LIST, pid, 0, &entry, sizeof(entry));
    if (rc != (int)sizeof(entry)) {
        return NO;
    }
    if (outPrio) {
        *outPrio = entry.priority;
    }
    if (outLimit) {
        *outLimit = entry.limit;
    }
    return YES;
}

static int32_t TVNCDetectMaxKernelPriority(void) {
    int size = memorystatus_control(MEMORYSTATUS_CMD_GET_PRIORITY_LIST, 0, 0, NULL, 0);
    if (size <= 0) {
        return -1;
    }
    size_t allocSize = (size_t)size + 32 * sizeof(memorystatus_priority_entry_t);
    memorystatus_priority_entry_t *list = (memorystatus_priority_entry_t *)malloc(allocSize);
    if (!list) {
        return -1;
    }
    int got = memorystatus_control(MEMORYSTATUS_CMD_GET_PRIORITY_LIST, 0, 0, list, allocSize);
    int32_t maxPrio = -1;
    if (got > 0) {
        size_t count = (size_t)got / sizeof(memorystatus_priority_entry_t);
        for (size_t i = 0; i < count; i++) {
            if (list[i].priority > maxPrio) {
                maxPrio = list[i].priority;
            }
        }
    }
    free(list);
    return maxPrio;
}

NS_INLINE
void BypassJetsamByProcess(pid_t me) {
    const char *prog = getprogname();
    BOOL isManager = (prog && strcmp(prog, "trollvncmanager") == 0);
    pid_t ppid = getppid();

    struct utsname uts;
    memset(&uts, 0, sizeof(uts));
    (void)uname(&uts);

    int32_t maxPrio = TVNCDetectMaxKernelPriority();
    int32_t targetPrio = -1;
    if (maxPrio >= 100) {
        targetPrio = isManager ? 130 : 120;
    } else if (maxPrio > 0 && maxPrio <= 21) {
        targetPrio = isManager ? 13 : 12;
    }
    int32_t taskLimitMB = isManager ? 128 : 256;

    int32_t beforePrio = -1;
    int32_t afterPrio = -1;
    int32_t afterLimit = -1;
    int32_t parentPrio = -1;
    (void)TVNCQueryPidPriority(me, &beforePrio, NULL);
    if (ppid > 1) {
        (void)TVNCQueryPidPriority(ppid, &parentPrio, NULL);
    }

    int rc_prio = -999;
    int err_prio = 0;
    if (targetPrio > 0) {
        memorystatus_priority_properties_t props = {targetPrio, 0};
        errno = 0;
        rc_prio = memorystatus_control(MEMORYSTATUS_CMD_SET_PRIORITY_PROPERTIES, me, 0, &props, sizeof(props));
        err_prio = (rc_prio < 0) ? errno : 0;
    }
    int rc_hwm = memorystatus_control(MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK, me, -1, NULL, 0);
    int rc_lim = memorystatus_control(MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT, me, (uint32_t)taskLimitMB, NULL, 0);
    int rc_mgmt = memorystatus_control(MEMORYSTATUS_CMD_SET_PROCESS_IS_MANAGED, me, 0, NULL, 0);
    int rc_frz = memorystatus_control(MEMORYSTATUS_CMD_SET_PROCESS_IS_FREEZABLE, me, 0, NULL, 0);
    int rc_dirty = proc_track_dirty(me, 0);

    (void)TVNCQueryPidPriority(me, &afterPrio, &afterLimit);
    if (ppid > 1) {
        (void)TVNCQueryPidPriority(ppid, &parentPrio, NULL);
    }

    fprintf(stderr,
            "[OhMyJetsam] v3.2-272.1 prog=%s pid=%d ppid=%d darwin=%s maxPrio=%d before=%d target=%d after=%d lim=%dMB parentPrio=%d rc=(p:%d/e%d h:%d l:%d m:%d f:%d d:%d)\n",
            prog ? prog : "unknown", (int)me, (int)ppid, uts.release,
            (int)maxPrio, (int)beforePrio, (int)targetPrio, (int)afterPrio,
            (int)afterLimit, (int)parentPrio,
            rc_prio, err_prio, rc_hwm, rc_lim, rc_mgmt, rc_frz, rc_dirty);
    fflush(stderr);
}

// marked as a constructor with the highest priority
__attribute__((constructor(101))) static void BypassJetsam(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^(void) {
        pid_t me = getpid();
        BypassJetsamByProcess(me);
    });
}

#endif
