package com.soundsible.android;

import static org.junit.Assert.fail;

import androidx.test.core.app.ActivityScenario;
import java.util.concurrent.TimeUnit;
import org.json.JSONObject;

/**
 * Drives the shared mobile player the APK renders, through the same controls a
 * listener touches. Every step waits for its control instead of assuming the
 * page is already there.
 *
 * Page helpers live in {@code window.__ui}, installed on demand because a
 * recreated activity starts a new page:
 * <ul>
 * <li>{@code __ui.row(title)}: the main control of the visible song row with that title;</li>
 * <li>{@code __ui.control(label)}: a visible button, link, tab or menu item by text or accessible name;</li>
 * <li>{@code __ui.item(label)}: a visible item of the open action menu or sheet;</li>
 * <li>{@code __ui.type(selector, value)}: types into a field the way input events arrive.</li>
 * </ul>
 */
final class SharedUi {
    private static final String HELPERS = "window.__ui??={"
        + "visible:e=>!!e&&!e.closest('[inert],[hidden],[aria-hidden=true]')&&e.getClientRects().length>0,"
        + "text:e=>(e?.textContent??'').replace(/\\s+/g,' ').trim(),"
        + "named(e,label){return this.text(e)===label||e.getAttribute('aria-label')===label||e.getAttribute('title')===label},"
        + "rows(scope){return Array.from((scope??document).querySelectorAll('[data-music-list-row]')).filter(r=>this.visible(r))},"
        + "row(title,scope){for(const r of this.rows(scope)){const m=r.querySelector('[data-row-main]')??r.querySelector('a');"
        + "const t=r.querySelector('[class*=title]');if(m&&(this.text(t)===title||this.text(m)===title))return m}return null},"
        + "rowOf(title,scope){return this.row(title,scope)?.closest('[data-music-list-row]')??null},"
        + "controls(){return Array.from(document.querySelectorAll('button,a[href],[role=button],[role=tab],[role=menuitem],[role=option],[role=switch],[role=radio],label')).filter(e=>this.visible(e))},"
        + "control(label){return this.controls().find(e=>this.named(e,label))??null},"
        + "prefixed(label){return this.controls().find(e=>this.text(e).startsWith(label)||(e.getAttribute('aria-label')??'').startsWith(label))??null},"
        + "menus(){return Array.from(document.querySelectorAll('[role=menu],[role=dialog],[data-action-menu],[data-sheet]')).filter(e=>this.visible(e))},"
        + "item(label){for(const m of this.menus().reverse()){const f=Array.from(m.querySelectorAll('button,[role=menuitem],a[href]')).find(e=>this.visible(e)&&this.named(e,label));if(f)return f}return null},"
        + "type(selector,value){const e=document.querySelector(selector);const set=Object.getOwnPropertyDescriptor(Object.getPrototypeOf(e),'value').set;"
        + "set.call(e,value);e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}));return true},"
        + "scroller(){return Array.from(document.querySelectorAll('[data-primary-scroll],[data-library-scroll]')).filter(e=>this.visible(e)).at(-1)??document.scrollingElement},"
        + "};";

    final StartupTest web = new StartupTest();
    final ActivityScenario<MainActivity> scenario;

    SharedUi(ActivityScenario<MainActivity> scenario) { this.scenario = scenario; }

    String eval(String script) throws Exception { return web.evaluate(scenario, HELPERS + script); }

    boolean check(String condition) throws Exception { return "true".equals(eval("!!(" + condition + ")")); }

    void waitFor(String condition) throws Exception { waitFor(condition, 30); }

    void waitFor(String condition, int seconds) throws Exception {
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(seconds);
        while (System.nanoTime() < deadline) {
            if (check(condition)) return;
            Thread.sleep(100);
        }
        fail(condition + ": " + eval("location.hash+' | '+document.body.innerText"));
    }

    static String quote(String value) { return JSONObject.quote(value); }

    /** Sets English, then connects and signs in through the first-run screens. */
    void signIn(String origin) throws Exception { signIn(origin, "member", "android-test"); }

    void signIn(String origin, String username, String password) throws Exception {
        web.awaitReady(scenario);
        eval("localStorage.setItem('lang','en')");
        scenario.recreate();
        web.awaitReady(scenario);
        connect(origin);
        login(username, password);
    }

    void connect(String origin) throws Exception {
        waitFor("document.querySelector('input[type=url]')");
        eval("__ui.type('input[type=url]'," + quote(origin) + ");document.querySelector('input[type=url]').form.requestSubmit()");
    }

    void login(String username, String password) throws Exception {
        waitFor("document.querySelector('#login-password')");
        eval("__ui.type('#login-username'," + quote(username) + ");__ui.type('#login-password'," + quote(password) + ");"
            + "document.querySelector('#login-password').form.requestSubmit()");
        awaitPlayer();
    }

    /** The signed-in shell: bottom navigation and a settled library. */
    void awaitPlayer() throws Exception {
        waitFor("document.querySelector('nav [data-nav-href]') && document.querySelector('[data-app-outlet]')", 40);
    }

    void go(String path) throws Exception {
        eval("location.hash=" + quote("#" + path));
        waitFor("location.hash===" + quote("#" + path) + " && document.querySelector('[data-app-outlet]')");
    }

    /** Waits for a visible control by its text or accessible name and presses it. */
    void tap(String label) throws Exception {
        waitFor("__ui.control(" + quote(label) + ")");
        eval("__ui.control(" + quote(label) + ").click()");
    }

    /** Presses the first visible control whose text or accessible name starts with the label. */
    void tapPrefixed(String label) throws Exception {
        waitFor("__ui.prefixed(" + quote(label) + ")");
        eval("__ui.prefixed(" + quote(label) + ").click()");
    }

    /** A held press on a card or link: what opens its menu on a touch screen. */
    void hold(String label) throws Exception {
        waitFor("__ui.prefixed(" + quote(label) + ")");
        eval("__ui.prefixed(" + quote(label) + ").dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}))");
        waitFor("__ui.menus().length");
    }

    /** Presses an item of the open action menu or sheet. */
    void choose(String label) throws Exception {
        waitFor("__ui.item(" + quote(label) + ")");
        eval("__ui.item(" + quote(label) + ").click()");
    }

    /** Presses the first item of the open menu or sheet whose text starts with the label. */
    void choosePrefixed(String label) throws Exception {
        String item = "__ui.menus().flatMap(m=>Array.from(m.querySelectorAll('button,[role=menuitem]'))).reverse()"
            + ".find(e=>__ui.visible(e)&&!e.disabled&&__ui.text(e).startsWith(" + quote(label) + "))";
        waitFor(item);
        eval(item + ".click()");
    }

    /** The entity page's own options button: its accessible name carries the collection status. */
    void entityOptions(String title) throws Exception {
        String button = "Array.from(document.querySelectorAll('[data-app-outlet] button')).find(b=>__ui.visible(b)"
            + "&&/^Options(: |$)/.test(b.getAttribute('aria-label')??'')&&b.getAttribute('aria-label')!==" + quote("Options: " + title) + ")";
        waitFor(button);
        eval(button + ".click()");
    }

    void dismiss() throws Exception {
        eval("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))");
        waitFor("!__ui.menus().length");
    }

    /** Scrolls the current list until the song row is rendered, and returns. */
    void reveal(String title) throws Exception {
        String row = "__ui.row(" + quote(title) + ")";
        boolean reset = false;
        long deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(30);
        while (System.nanoTime() < deadline) {
            if ("true".equals(eval("(()=>{const r=" + row + ";if(!r)return false;r.scrollIntoView({block:'nearest'});return true})()"))) return;
            if (!reset) { eval("__ui.scroller().scrollTop=0"); reset = true; }
            else eval("(()=>{const p=__ui.scroller();p.scrollTop=p.scrollTop>=p.scrollHeight-p.clientHeight-1?0:p.scrollTop+Math.max(1,p.clientHeight*.75)})()");
            Thread.sleep(120);
        }
        fail("Row not reached: " + title + ": " + eval("location.hash+' | '+document.body.innerText"));
    }

    void playRow(String title) throws Exception {
        reveal(title);
        eval("__ui.row(" + quote(title) + ").click()");
    }

    void rowMenu(String title) throws Exception {
        reveal(title);
        eval("__ui.rowOf(" + quote(title) + ").querySelector('[data-row-menu]').click()");
    }

    /** Song search on the Search tab; results come from the catalogue and the library. */
    void search(String query) throws Exception {
        go("/search");
        waitFor("document.querySelector('[data-app-outlet] input[type=search]')");
        eval("__ui.type('[data-app-outlet] input[type=search]'," + quote(query) + ")");
    }

    /** Mirrors the native programme into {@code window[name]} every 100 ms. */
    void watchProgram(String name) throws Exception {
        eval("window.__watch_" + name + "??=setInterval(()=>Capacitor.Plugins.SoundsiblePlayback.state().then(s=>window." + name + "=s),100)");
        waitFor("window." + name + "?.ready===true");
    }

    /** Sends a native programme command built from the current state. */
    void command(String fields) throws Exception {
        eval("Capacitor.Plugins.SoundsiblePlayback.state().then(s=>Capacitor.Plugins.SoundsiblePlayback.command({...s," + fields + "}))");
    }

    String miniPlayer() { return "document.querySelector('[data-omni-player]')"; }

    String player() { return "document.querySelector('[data-player-surface-open]')"; }

    void closePlayer() throws Exception {
        eval(player() + "?.querySelector('[data-no-surface-swipe] button[aria-label=Close]')?.click()");
        waitFor("!" + player());
    }

    /** A control of the open full player, by text or accessible name. */
    void tapInPlayer(String label) throws Exception {
        String control = "Array.from(" + player() + "?.querySelectorAll('button,a[href],[role=tab]')??[]).find(e=>__ui.visible(e)&&__ui.named(e," + quote(label) + "))";
        waitFor(control);
        eval(control + ".click()");
    }

    void settings(String section) throws Exception { go("/settings/" + section); }

    void select(String selector, String value) throws Exception {
        waitFor("document.querySelector(" + quote(selector) + ")");
        eval("(()=>{const e=document.querySelector(" + quote(selector) + ");e.value=" + quote(value) + ";e.dispatchEvent(new Event('change',{bubbles:true}))})()");
    }

    /** Settings → Account → Sign out, confirmed; ends on the sign-in form. */
    void signOut() throws Exception {
        settings("account");
        tap("Sign out");
        choose("Sign out");
        waitFor("document.querySelector('#login-password') && !document.querySelector('[data-omni-player]')");
    }

    /** Swipes the mini-player away to the left, which ends playback on a phone. */
    void dismissMiniPlayer() throws Exception {
        waitFor(miniPlayer());
        eval("(()=>{const e=" + miniPlayer() + ";const r=e.getBoundingClientRect();const y=r.top+r.height/2;"
            + "const fire=(type,x)=>e.dispatchEvent(new PointerEvent(type,{pointerId:7,pointerType:'touch',isPrimary:true,clientX:x,clientY:y,bubbles:true}));"
            + "fire('pointerdown',r.right-20);fire('pointermove',r.right-60);fire('pointermove',r.right-200);fire('pointerup',r.right-200)})()");
    }

    /** Drags the mini-player's seek bar to a position in seconds. */
    void seekTo(int seconds) throws Exception {
        String seek = miniPlayer() + "?.querySelector('input[type=range]')";
        waitFor(seek);
        eval("(()=>{const e=" + seek + ";const set=Object.getOwnPropertyDescriptor(HTMLInputElement.prototype,'value').set;set.call(e,'" + seconds + "');"
            + "e.dispatchEvent(new Event('input',{bubbles:true}));e.dispatchEvent(new Event('change',{bubbles:true}))})()");
    }

    void openPlayer() throws Exception {
        // Its label names the mode: "NORMAL: song" or "DJ: song".
        String open = miniPlayer() + "?.querySelector('button[aria-label^=\"NORMAL:\"],button[aria-label^=\"DJ:\"]')";
        waitFor(open);
        eval(open + ".click()");
        waitFor("document.querySelector('[data-player-surface-open]')");
    }
}
