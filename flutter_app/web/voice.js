// Browser speech, wrapped so Dart sees two small functions. Nothing listens until it is called.
window.vehicleVoice = {
  canListen: () => 'SpeechRecognition' in window || 'webkitSpeechRecognition' in window,
  listen(onText, onEnd) {
    const Recognition = window.SpeechRecognition || window.webkitSpeechRecognition;
    const r = new Recognition();
    r.lang = 'en-US';
    r.interimResults = false;
    let problem = '';
    r.onresult = (e) => onText(e.results[0][0].transcript);
    r.onerror = (e) => {
      problem = {
        'not-allowed': 'Microphone access is blocked. Allow it in your browser settings.',
        'no-speech': 'I did not hear anything. Try again.',
        network: 'The browser speech service is not reachable.',
      }[e.error] || 'Voice input did not work. Try typing instead.';
    };
    r.onend = () => onEnd(problem);
    r.start();
    return () => r.stop();
  },
  speak(text) {
    speechSynthesis.cancel();
    speechSynthesis.speak(new SpeechSynthesisUtterance(text));
  },
  quiet: () => speechSynthesis.cancel(),
};
