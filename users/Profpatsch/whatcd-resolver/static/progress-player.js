class ProgressPlayer extends HTMLElement {
  constructor() {
    super();
    this.attachShadow({ mode: 'open' });
    this.audio = new Audio();
  }

  connectedCallback() {
    let opts = {
      src: this.getAttribute('src') || '',
      coverArt: this.getAttribute('coverart') || '',
      title: this.getAttribute('title') || 'Unknown Title',
      artist: this.getAttribute('artist') || 'Unknown Artist',
    };
    this.audio.src = opts.src;
    this.render(opts);
    this.attachEvents();
  }

  playIcon = `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="black"><path d="M8 5v14l11-7z"/></svg>`;
  pauseIcon = `<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="black"><path d="M6 19h4V5H6v14zm8-14v14h4V5h-4z"/></svg>`;

  render(opts) {
    this.shadowRoot.innerHTML = `
      <style>
        :host {
          display: grid;
          grid-template-columns: auto 1fr auto;
          grid-template-rows: auto auto auto;
          border: 1px solid #ddd;
          border-radius: 8px;
          width: 100%;
          max-width: 400px;
          overflow: hidden;
          background: white;
          font-family: Arial, sans-serif;
          box-shadow: 0 2px 8px rgba(0, 0, 0, 0.1);
        }
        .cover-art {
          width: 100%;
          grid-row: 1 / 1;
          grid-column: 1 / 4;
          aspect-ratio: 1 / 1;
          object-fit: cover;
          background: #f0f0f0; /* Nice grey background */
          transition: opacity 0.5s ease-in-out;
        }
        .info {
          grid-row: 2 / 2;
          grid-column: 1 / 4;
          text-align: right;
          padding: 8px 12px;
          color: #333;
          font-size: 14px;
        }
        .title {
          font-weight: bold;
          font-size: 16px;
        }
        button {
          grid-row: 3 / 3;
          grid-column: 1 / 1;
          background: none;
          border: none;
          padding: 5px 8px;
          cursor: pointer;
          display: grid;
          justify-content: center;
        }
        button:hover {
          opacity: 0.7;
        }
        input[type='range'] {
          grid-row: 3 / 3;
          grid-column: 2 / 2;
          margin: 0;
        }
        .time-display {
          grid-row: 3 / 3;
          grid-column: 3 / 3;
          padding: 0 10px;
          align-self: center;
          font-size: 14px;
          min-width: 60px;
          text-align: right;
          color: #555;
        }
      </style>
      <img src="" id="coverart" alt="Cover Art" class="cover-art">
      <div class="info">
        <div class="title">${opts.title}</div>
        <div class="artist">${opts.artist}</div>
      </div>
      <button id="toggle"></button>
      <input type="range" id="progress" value="0" min="0" max="100" step="1">
      <span class="time-display" id="time-display">0:00 / 0:00</span>
    `;
    this.shadowRoot.querySelector('#coverart').src = opts.coverArt;
    this.shadowRoot.querySelector('#toggle').innerHTML = this.playIcon;
  }

  attachEvents() {
    const button = this.shadowRoot.querySelector('#toggle');
    const progress = this.shadowRoot.querySelector('#progress');
    const timeDisplay = this.shadowRoot.querySelector('#time-display');
    const coverart = this.shadowRoot.querySelector('#coverart');

    const playPause = () => {
      if (this.audio.paused) {
        this.audio.play();
        button.innerHTML = this.pauseIcon;
      } else {
        this.audio.pause();
        button.innerHTML = this.playIcon;
      }
    };

    button.addEventListener('click', () => {
      playPause();
    });
    coverart.addEventListener('click', () => {
      playPause();
    });

    this.audio.addEventListener('timeupdate', () => {
      progress.value = (this.audio.currentTime / this.audio.duration) * 100 || 0;
      timeDisplay.textContent = `${this.formatTime(
        this.audio.currentTime,
      )} / ${this.formatTime(this.audio.duration)}`;
    });

    progress.addEventListener('input', () => {
      this.audio.currentTime = (progress.value / 100) * this.audio.duration;
    });

    this.audio.addEventListener('loadedmetadata', () => {
      timeDisplay.textContent = `0:00 / ${this.formatTime(this.audio.duration)}`;
    });
  }

  formatTime(seconds) {
    const mins = Math.floor(seconds / 60) || 0;
    const secs = Math.floor(seconds % 60) || 0;
    return `${mins}:${secs.toString().padStart(2, '0')}`;
  }
}

customElements.define('progress-player', ProgressPlayer);
