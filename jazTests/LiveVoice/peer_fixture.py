# /// script
# requires-python = ">=3.12"
# dependencies = ["aiortc==1.15.0", "aiohttp==3.14.3"]
# ///
"""Local WebRTC test peer. Exchanges media in memory; never saves microphone audio."""

import asyncio
import fractions
import json
import math
import os
import time

from aiohttp import web
from aiortc import AudioStreamTrack, RTCConfiguration, RTCPeerConnection, RTCSessionDescription
from aiortc.mediastreams import MediaStreamError
from av import AudioFrame


class ToneTrack(AudioStreamTrack):
    def __init__(self):
        super().__init__()
        self.samples_sent = 0
        self.started = time.monotonic()

    async def recv(self):
        rate = 48000
        count = 960
        delay = self.started + self.samples_sent / rate - time.monotonic()
        if delay > 0:
            await asyncio.sleep(delay)
        frame = AudioFrame(format='s16', layout='mono', samples=count)
        samples = [int(80 * math.sin(2 * math.pi * 440 * (self.samples_sent + index) / rate)) for index in range(count)]
        data = b''.join(sample.to_bytes(2, 'little', signed=True) for sample in samples)
        frame.planes[0].update(data)
        frame.sample_rate = rate
        frame.time_base = fractions.Fraction(1, rate)
        frame.pts = self.samples_sent
        self.samples_sent += count
        return frame


peers = set()
events = []


async def offer(request):
    payload = await request.json()
    peer = RTCPeerConnection(RTCConfiguration(iceServers=[]))
    peers.add(peer)
    peer.addTrack(ToneTrack())
    call_events = []
    events.append(call_events)

    @peer.on('connectionstatechange')
    async def state_changed():
        call_events.append({'connection': peer.connectionState})
        print(json.dumps(call_events[-1]), flush=True)
        if peer.connectionState == 'failed':
            await peer.close()
        if peer.connectionState == 'closed':
            peers.discard(peer)

    @peer.on('datachannel')
    def channel_opened(channel):
        call_events.append({'channel': channel.label})
        channel.send(json.dumps({'type': 'session.started'}))

        @channel.on('message')
        def message_received(message):
            value = json.loads(message)
            call_events.append({'message_type': value.get('type')})
            if value.get('type') == 'session.close':
                channel.send(json.dumps({'type': 'session.closed'}))

    @peer.on('track')
    def track_received(track):
        async def consume():
            try:
                frames = 0
                while track.readyState == 'live':
                    await track.recv()
                    frames += 1
                    if frames == 1:
                        call_events.append({'microphone_frames_received': frames})
                        print(json.dumps(call_events[-1]), flush=True)
            except MediaStreamError:
                return

        asyncio.create_task(consume())

    await peer.setRemoteDescription(RTCSessionDescription(sdp=payload['sdp'], type='offer'))
    if request.query.get('microphone') == 'off':
        for transceiver in peer.getTransceivers():
            if transceiver.kind == 'audio':
                transceiver.direction = 'sendonly'
    await peer.setLocalDescription(await peer.createAnswer())
    return web.json_response({'provider': 'openai', 'sdp': peer.localDescription.sdp}, status=201)


async def status(request):
    return web.json_response({'events': events})


async def cleanup(app):
    await asyncio.gather(*(peer.close() for peer in list(peers)))


app = web.Application(client_max_size=128 * 1024)
app.router.add_post('/offer', offer)
app.router.add_get('/status', status)
app.on_shutdown.append(cleanup)
if __name__ == '__main__':
    port = int(os.environ.get('JAZ_VOICE_FIXTURE_PORT', '18761'))
    web.run_app(app, host='127.0.0.1', port=port, print=lambda value: print(value, flush=True))
