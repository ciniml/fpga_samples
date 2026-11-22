# keepouts in board coordinates (mm from the top-left corner)
CFG = {
    'Pmod_DP_Main': {
        'nets': ['AUX_P', 'AUX_N', 'HPD', 'HPD_INT_N', 'CONFIG1', 'CONFIG2', 'DP_PWR'],
        'keepouts': [
            # main link lanes (F.Cu tracks and all vias)
            {'poly': [(5.0, 14.3), (11.2, 14.3), (11.2, 20.6), (14.2, 23.4), (14.2, 39.6), (2.4, 39.6),
                      (2.4, 21.2), (5.0, 21.2)], 'layers': ['F.Cu'], 'vias': True},
        ],
    },
    'Pmod_DP_AUX': {
        'nets': None,
        'keepouts': [],
    },
    'Pmod_DP_TypeC': {
        'nets': None,
        'keepouts': [
            # high-speed region: J2 -> U1 and the main link (F.Cu tracks and vias)
            {'poly': [(2.0, 7.0), (9.0, 7.0), (9.0, 14.7), (2.2, 14.7)], 'layers': ['F.Cu'], 'vias': True},
            {'poly': [(2.2, 18.5), (9.0, 18.5), (14.4, 23.9), (14.4, 44.95), (2.4, 44.95), (2.4, 18.5)],
             'layers': ['F.Cu'], 'vias': True},
        ],
        'time_limit': 300,
    },
}
